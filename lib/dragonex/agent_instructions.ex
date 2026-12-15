defmodule Dragonex.AgentInstructions do
  @moduledoc """
  Envía el prefijo de rol vigente junto al historial compartido de partida.

  exAgent solo inserta sus instrucciones cuando el historial está vacío; el
  adaptador de Chat usa los mensajes, no `params.instructions`. La historia
  reconstruida desde eventos no trae ese prefijo. Esta capability lo añade
  a cada petición después de compactar, conservando resúmenes y conversación.
  No cambia el historial canónico ni los índices de mensajes nuevos del run.

  Si el mismo actor ya publicó prosa intermedia en este turno, la petición
  recuerda que esa prosa ya se ve en la mesa. La guía no oculta ni elimina
  eventos, ni convierte una respuesta intermedia en un turno terminado.

  Un rechazo de argumentos puede acompañar el siguiente intento con una guía
  estática de schema. Solo recibe la causa normalizada, nunca el cuerpo del
  proveedor; la guía queda fuera del historial canónico.

  Después de una petición del mismo beat, proyecta el World vigente leído de
  Session. El resumen inicial permanece en la historia; esta foto temporal
  evita presentar sus objetivos o recursos anteriores como estado actual.

  Orden de la petición, pensado para la caché de prompt por prefijo: primero
  el rol (instrucciones estables de la partida), después la historia, y al
  final, en un mensaje propio, las notas que cambian en cada petición
  (reintento, continuación y World vigente). Así el prefijo que escribió la
  petición anterior sigue siendo válido. Las notas van como texto de usuario
  marcado como nota del motor: Anthropic convierte cualquier mensaje de
  sistema en parte del `system` inicial y lo invalidaría.
  """

  use ExAgent.Capability
  use Gettext, backend: Dragonex.Gettext

  alias ExAgent.Message.{Part, Request}
  alias ExAgent.Session.SharedState

  @enforce_keys [:role]
  defstruct [:role]

  # Runtime texts: the table locale decides the language. The world
  # prefix also identifies stale projections, so it is read per request.
  defp world_prefix, do: dgettext("prompts", "WORLD VIGENTE:")

  defp turn_continuation do
    dgettext(
      "prompts",
      "CONTINUACIÓN DEL TURNO: La prosa que emitiste antes de las herramientas " <>
        "ya se publicó en la mesa. No la vuelvas a narrar ni la reformules tras " <>
        "recibir los resultados. Añade solo una consecuencia o respuesta nueva, " <>
        "en una o dos frases, y conserva los datos reales de las herramientas. " <>
        "Si no hay información nueva, cierra con una frase breve sin repetir " <>
        "la descripción. No repitas herramientas ni efectos ya aplicados."
    )
  end

  defp argument_retry do
    dgettext(
      "prompts",
      "REINTENTO DE HERRAMIENTAS: La petición anterior fue rechazada por argumentos " <>
        "inválidos. Revisa el JSON Schema completo de cada herramienta y envía " <>
        "un objeto JSON que cumpla sus propiedades obligatorias y tipos, incluido " <>
        "cualquier objeto contenedor obligatorio. No uses parámetros posicionales " <>
        "ni campos fuera de ese esquema. No escribas la llamada como prosa ni " <>
        "inventes su resultado. Conserva los efectos ya confirmados y sus recibos; " <>
        "no vuelvas a ejecutarlos."
    )
  end

  @impl true
  def before_model_request(%__MODULE__{role: role}, request, ctx) do
    Dragonex.I18n.adopt(ctx.deps)
    instructions = [%Part.System{content: role}]

    current =
      instructions
      |> Enum.map(& &1.content)
      |> MapSet.new()
      |> MapSet.put(turn_continuation())
      |> MapSet.put(argument_retry())

    prefix_mark = world_prefix()

    history =
      request.messages
      |> Enum.flat_map(fn
        %Request{parts: parts} = message ->
          parts =
            Enum.reject(parts, fn
              %Part.System{content: content} when is_binary(content) ->
                MapSet.member?(current, content) or String.starts_with?(content, prefix_mark)

              %Part.User{content: content} when is_binary(content) ->
                String.starts_with?(content, engine_note_mark())

              _ ->
                false
            end)

          if parts == [], do: [], else: [%{message | parts: parts}]

        message ->
          [message]
      end)

    notes = argument_retry_parts(ctx) ++ continuation_parts(ctx) ++ world_parts(ctx)

    {:ok, %{request | messages: [%Request{parts: instructions} | history] ++ tail(notes)}}
  end

  # The per-request notes ride after the history, each marked as an engine
  # note, so the role and the history stay a stable, cacheable prefix.
  defp tail([]), do: []

  defp tail(notes) do
    mark = engine_note_mark()
    [%Request{parts: Enum.map(notes, &%Part.User{content: mark <> "\n" <> &1.content})}]
  end

  @doc "Marca que abre las notas del motor (no las dice ningún jugador)."
  def engine_note_mark,
    do: dgettext("prompts", "[NOTA DEL MOTOR — no la dice ningún jugador; no la cites]")

  defp argument_retry_parts(%{deps: %{model_retry: :invalid_tool_arguments}}),
    do: [%Part.System{content: argument_retry()}]

  defp argument_retry_parts(_), do: []

  defp world_parts(%{
         run_step: step,
         deps: %{
           state: %SharedState{} = shared,
           beat: %{actor: actor},
           participant_kinds: kinds
         }
       })
       when is_integer(step) and step > 1 and is_binary(actor) and actor != "" and
              is_map(kinds) do
    case SharedState.read(shared) do
      {:ok, %Dragonex.World{} = world} ->
        ending =
          if Dragonex.World.combat_over?(world) and
               not Dragonex.World.has_living_enemies?(world),
             do:
               dgettext(
                 "prompts",
                 "No hay enemigos presentes con PG positivos. No son objetivos de otro ataque; " <>
                   "el cierre del combate corresponde al motor."
               ) <> "\n",
             else: ""

        content =
          world_prefix() <>
            " " <>
            dgettext(
              "prompts",
              "Estado confirmado después de las herramientas de este beat. Prevalece sobre " <>
                "los objetivos, recursos y entorno del WORLD inicial. Conserva los recibos; no " <>
                "repitas efectos ni inventes acciones o cambios de turno."
            ) <>
            "\n" <>
            ending <> Dragonex.Brief.world_brief(world, actor, "dm", kinds)

        [%Part.System{content: content}]

      _ ->
        []
    end
  end

  defp world_parts(_), do: []

  defp continuation_parts(%{
         deps: %{beat: %{game_id: game_id, actor: actor, turn_id: turn_id}}
       })
       when is_integer(game_id) and is_binary(actor) and actor != "" and
              is_binary(turn_id) and turn_id != "" do
    if Dragonex.Games.intermediate_narration?(game_id, actor, turn_id),
      do: [%Part.System{content: turn_continuation()}],
      else: []
  end

  defp continuation_parts(_), do: []
end
