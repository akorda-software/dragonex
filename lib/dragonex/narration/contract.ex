defmodule Dragonex.Narration.Contract do
  @moduledoc """
  Boundary for structured narration in the DM, PC and manual resolver runs.

  Use with `output: Dragonex.Narration` and Events. Free response text stays
  in the native private continuation. Structured tool arguments feed previews.
  Call publish_result/2 after the run succeeds to verify completion.
  The terminal output must be isolated, paired with its native successful
  return and compatible with the beat's current resolution requirements.

  This boundary never executes skipped tools or modifies native tool frames.
  Game owns durable publication/checkpoints; no rule outcome or cost originates
  here. Rejected completion preserves all already paid effects.
  """
  use Gettext, backend: Dragonex.Gettext
  alias Dragonex.{Events, Narration}

  alias Dragonex.Game.{
    AttackResolution,
    DeathSaveResolution,
    InventoryResolution,
    NPCMemoryResolution,
    RunLifecycle,
    WaitResolution
  }

  alias ExAgent.Message.{Part, Request, Response}

  @incomplete [:length, :content_filter, :unknown, :incomplete, :error]

  @doc "Stable instructions for the explicit public narration protocol."
  def instruction do
    dgettext(
      "prompts",
      "SALIDA PÚBLICA: el texto libre de tus respuestas es privado y no se publica. " <>
        "Para una declaración o reacción intermedia usa narrate con text, sin deliberación interna. " <>
        "Resuelve reglas con las herramientas correspondientes y consulta sus resultados. " <>
        "Cierra con una llamada aislada a final_result con text: no la combines con ninguna otra herramienta. " <>
        "Lo publicado con narrate ya está a la vista: final_result continúa desde ahí con lo nuevo " <>
        "(resultados y consecuencias), sin copiarlo, citarlo de nuevo ni parafrasearlo. " <>
        "Solo el texto validado se publicará. No des por resueltas esperas ni aclaraciones de PNJ sin su comprobante. " <>
        "Al resolver una declaración humana no escribas nuevas palabras o gestos del jugador; " <>
        "omite narrate. Si el motor tiró dados, devuelve en final_result una frase en tercera persona " <>
        "con la consecuencia visible de esos resultados (el golpe, el fallo, lo que descubre), sin repetir " <>
        "sus palabras. Si el motor rechazó lo declarado (un arma que no lleva, un conjuro que no conoce, " <>
        "un objetivo que no está), no lo sustituyas por otra acción: final_result explica en una frase, " <>
        "en tercera persona, qué lo impide y qué tiene a mano. Sin tiradas ni rechazos, basta un reconocimiento breve."
    )
  end

  @doc "Identify failed public closure without treating it as a completed actor turn."
  def error?({:output_validation_failed, {:narration_contract, _}}), do: true
  def error?({:narration_contract, _}), do: true
  def error?({:output_retries_exhausted, _}), do: true
  def error?({:unexpected_model_behavior, {:output_retries_exhausted, _}}), do: true
  def error?({:content_filter, _}), do: true
  def error?({:incomplete_response, _finish}), do: true
  def error?({:incomplete_model_response, finish}) when finish in @incomplete, do: true

  def error?(
        {:model_request_failed, %ExAgent.RequestError{reason: {:incomplete_response, finish}}}
      )
      when finish in [:content_filter, :unknown, :incomplete, :error],
      do: true

  def error?(_), do: false

  def feedback({:narration_contract, reason}), do: feedback(reason)

  def feedback(:mixed_completion),
    do:
      dgettext(
        "prompts",
        "El cierre fue rechazado: las herramientas junto a final_result no se ejecutaron."
      ) <> " " <> instruction()

  def feedback({:mixed_completion, [_ | _] = dropped}),
    do:
      dgettext(
        "prompts",
        "El cierre fue rechazado y NO se ejecutó: %{tools}. No fueron rechazadas: el motor no llegó a verlas. " <>
          "Vuelve a llamarlas ahora, solas y con los mismos datos; cuando el motor las confirme, " <>
          "cierra con final_result en una respuesta aparte.",
        tools: Enum.join(dropped, ", ")
      ) <> " " <> instruction()

  def feedback({:mixed_completion, _}), do: feedback(:mixed_completion)

  def feedback(:wait_unresolved),
    do:
      dgettext("prompts", "Registra primero la resolución de la espera con advance_time.") <>
        " " <> separate_receipt()

  def feedback(:npc_memory_unresolved),
    do:
      dgettext(
        "prompts",
        "Registra primero la aclaración de la fuente pendiente con record_npc_statement."
      ) <> " " <> separate_receipt()

  def feedback(:inventory_unresolved),
    do:
      dgettext(
        "prompts",
        "Registra primero el inventario: grant_item, remove_item o confirm_inventory_unchanged. " <>
          "Si nada cambia de manos (solo saca, mira o usa algo que ya lleva), llama confirm_inventory_unchanged."
      ) <> " " <> separate_receipt()

  def feedback(:death_save_unresolved),
    do:
      dgettext(
        "prompts",
        "Registra primero la salvación de muerte pendiente con make_death_save; no consume la acción."
      ) <> " " <> separate_receipt()

  def feedback(:attack_unresolved),
    do:
      dgettext(
        "prompts",
        "La declaración es un ataque en su turno de combate y el motor no ha tirado nada. Resuélvelo ahora con " <>
          "make_attack o cast_spell contra el objetivo declarado. Si de verdad no puede (fuera de alcance, " <>
          "una condición que no se cumple), cierra explicando en una frase, en tercera persona, por qué."
      )

  def feedback(:human_voice_owned),
    do:
      dgettext("prompts", "La voz del jugador procede de su declaración original; omite narrate.") <>
        " " <> instruction()

  # r13 D #17: the generic «needs a non-empty text» did not say the filter
  # had removed everything; the model resent the same prose and gave up.
  def feedback(:echoed_speech),
    do:
      dgettext(
        "prompts",
        "No se publicó: todo tu texto repite lo que la mesa ya leyó. Escribe solo lo que cambia ahora " <>
          "(una reacción, un detalle nuevo, una consecuencia) en 1-3 frases, sin volver a contar lo anterior."
      ) <> " " <> instruction()

  def feedback({:unpublished_text, free}),
    do:
      dgettext(
        "prompts",
        "Tu texto anterior NO se publicó: nadie en la mesa lo ha leído. Era: «%{free}». " <>
          "Ponlo entero en final_result (corrígelo si hace falta), no un resumen de que ya se dijo.",
        free: String.slice(free, 0, 1200)
      ) <> " " <> instruction()

  def feedback(:empty_speech),
    do:
      dgettext(
        "prompts",
        "El filtro de la mesa eliminó todo tu texto: no digas quién actúa primero, que empieza o termina " <>
          "el combate, de quién es el turno, ni gestos o palabras de los PJ. Reescríbelo describiendo solo " <>
          "lo que se ve: criaturas, lugar y lo que hacen los PNJ."
      ) <> " " <> instruction()

  def feedback(_),
    do:
      dgettext(
        "prompts",
        "La narración pública necesita text no vacío, UTF-8 válido y hasta 8000 caracteres."
      ) <> " " <> instruction()

  # exAgent does not run tools sent alongside final_result; the model reads
  # their "not executed" stubs as a refusal and resends final_result alone.
  defp separate_receipt,
    do:
      dgettext(
        "prompts",
        "Ninguna herramienta enviada junto a final_result se ejecutó. En esta respuesta llama SOLO a esa herramienta; cuando el motor la confirme, cierra con final_result en una respuesta aparte."
      )

  @doc "Check the proposed public closure before any publication."
  def validate_output(
        %Narration{text: text},
        %{deps: %{beat: _} = deps, messages: messages} = ctx
      ) do
    Dragonex.I18n.adopt(deps)

    with :ok <- isolated_output(List.last(messages)),
         :ok <- unpublished_text(messages, text, deps),
         :ok <- requirements(deps),
         {:ok, _, _} <- Events.prepare_speech(deps, text, true) do
      :ok
    else
      {:error, reason} when reason in [:cancelled, :invalid_context] ->
        {:error, reason}

      {:error, reason} ->
        Dragonex.GameAI.Telemetry.rejection(ctx, "narration", inspect(reason))
        correction(reason, deps)
    end
  end

  # Standalone simulations can use the typed schema without a table.
  def validate_output(%Narration{}, _ctx), do: :ok

  defp correction(reason, %{game_owner: pid, beat_owner: owner, beat: %{turn_id: id}})
       when is_pid(pid) do
    case GenServer.call(pid, {:narration_correction, id, owner}) do
      :ok -> {:retry, feedback(reason)}
      :closed -> {:error, {:narration_contract, reason}}
    end
  end

  defp correction(reason, _), do: {:retry, feedback(reason)}

  # r10 A #52, D, E, F #294: the generic «tools next to final_result did not
  # run» let the model assume the testimony/fact was rejected, and it closed
  # without it. Name what was dropped so it is called again on its own.
  defp isolated_output(%Response{} = response) do
    case Response.tool_calls(response) do
      [_, _ | _] = calls ->
        dropped =
          for %Part.ToolCall{tool_name: name} <- calls,
              name != "final_result",
              uniq: true,
              do: name

        {:error, {:mixed_completion, dropped}}

      _ ->
        :ok
    end
  end

  defp isolated_output(_), do: :ok

  # r16 E #12, #70, #120, B #126: the model answered in free text, exAgent
  # asked for final_result, and the model — believing the answer was read —
  # closed with a summary («The steward's answer hangs in the air»). Free
  # text of 60+ chars that the closure barely keeps is sent back once.
  @free_text_min 60
  @free_text_kept 0.5

  @doc false
  def unpublished_text(messages, text, deps) when is_list(messages) and is_binary(text) do
    with [_ | _] = earlier <- Enum.drop(messages, -1),
         free when is_binary(free) <- last_free_text(earlier),
         true <- String.length(free) >= @free_text_min,
         true <- Dragonex.SpeechEcho.coverage(free, text) < @free_text_kept,
         true <- Dragonex.RollLog.first?(deps[:roll_log], :unpublished_text) do
      {:error, {:unpublished_text, free}}
    else
      _ -> :ok
    end
  end

  def unpublished_text(_messages, _text, _deps), do: :ok

  # The latest model response that was only text (no tool call): exAgent
  # answers it with its «Please call final_result» retry.
  # Only this run: the search stops at the beat's own user prompt, so free
  # text from an older beat in the history never counts.
  defp last_free_text(messages) do
    Enum.reduce_while(Enum.reverse(messages), nil, fn
      %Response{parts: parts}, _ ->
        case free_text(parts) do
          nil -> {:cont, nil}
          found -> {:halt, found}
        end

      %Request{parts: parts}, _ ->
        if Enum.any?(parts, &match?(%Part.User{}, &1)), do: {:halt, nil}, else: {:cont, nil}

      _, _ ->
        {:cont, nil}
    end)
  end

  # nil keeps searching older messages; "" stops (the response called a tool).
  defp free_text(parts) do
    if Enum.any?(parts, &match?(%Part.ToolCall{}, &1)) do
      ""
    else
      text =
        parts
        |> Enum.flat_map(fn
          %Part.Text{content: c} when is_binary(c) -> [c]
          _ -> []
        end)
        |> Enum.join("\n")
        |> String.trim()

      if text == "", do: nil, else: text
    end
  end

  @doc "Publish only a completed structured result whose required effects are committed."
  def publish_result(%{output: %Narration{text: text}} = result, deps) do
    with :ok <- completion(result),
         :ok <- requirements(deps),
         {:ok, speech} <- Events.publish_completed_speech(deps, text) do
      {:ok, speech}
    else
      {:error, reason} -> {:error, {:narration_contract, reason}}
    end
  end

  def publish_result(_, _), do: {:error, {:narration_contract, :invalid_output}}

  @doc "Publish explicit intermediate prose without making a completion receipt."
  def publish_intermediate(attrs, deps) do
    with {:ok, %Narration{text: text}} <- ExAgent.OutputSchema.validate(Narration, attrs),
         :ok <- requirements(deps),
         :ok <- model_voice(deps),
         {:ok, speech} <- Events.publish_intermediate_speech(deps, text) do
      {:ok, speech}
    else
      {:error, reason} -> {:error, {:narration_contract, reason}}
    end
  end

  defp model_voice(%{beat: %{human_declaration: text}}) when is_binary(text) and text != "",
    do: {:error, :human_voice_owned}

  defp model_voice(_), do: :ok

  # Only the last Response in this run can prove its completion. Looking in
  # full messages could mistake a previous beat's final_result for this one.
  defp completion(%{output: output, new_messages: messages}) when is_list(messages) do
    case Enum.reverse(messages) do
      [%Request{parts: returns}, %Response{finish_reason: finish} = response | _]
      when finish in [:tool_calls, :stop] ->
        case Response.tool_calls(response) do
          [%Part.ToolCall{tool_name: "final_result"} = call] ->
            with {:ok, args} <- args(call.args),
                 {:ok, ^output} <- ExAgent.OutputSchema.validate(Narration, args),
                 true <- successful_return?(returns, call) do
              :ok
            else
              _ -> {:error, :invalid_completion}
            end

          [_, _ | _] ->
            {:error, :mixed_completion}

          _ ->
            {:error, :invalid_completion}
        end

      _ ->
        {:error, :invalid_completion}
    end
  end

  defp completion(_), do: {:error, :invalid_completion}

  defp args(args) when is_map(args), do: {:ok, args}
  defp args(args) when is_binary(args), do: Jason.decode(args)
  defp args(_), do: {:error, :invalid_args}

  # Success needs the paired "ok" and an explicit succeeded status (a forged
  # status on an otherwise native return is rejected).
  defp successful_return?(
         [
           %Part.ToolReturn{
             tool_name: "final_result",
             tool_call_id: id,
             content: "ok",
             status: :succeeded
           }
         ],
         %Part.ToolCall{tool_call_id: id}
       ),
       do: true

  defp successful_return?(_, _), do: false

  defp requirements(%{beat: %{game_id: game_id, actor: actor, turn_id: turn_id}} = deps)
       when is_integer(game_id) and game_id > 0 and is_binary(actor) and actor != "" and
              is_binary(turn_id) and turn_id != "" do
    cond do
      not RunLifecycle.alive?(deps) -> {:error, :cancelled}
      DeathSaveResolution.waiting?(deps) -> {:error, :death_save_unresolved}
      WaitResolution.waiting?(deps) -> {:error, :wait_unresolved}
      NPCMemoryResolution.waiting?(deps) -> {:error, :npc_memory_unresolved}
      InventoryResolution.waiting?(deps) -> {:error, :inventory_unresolved}
      AttackResolution.unresolved?(deps) -> {:error, :attack_unresolved}
      true -> :ok
    end
  end

  defp requirements(_), do: {:error, :invalid_context}
end
