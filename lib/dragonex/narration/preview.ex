defmodule Dragonex.Narration.Preview do
  @moduledoc """
  Live preview of structured narration while the model is still generating it
  (R16). The public text travels as the `text` argument of `narrate` or
  `final_result`; exAgent forwards the raw argument JSON fragments
  in Server events. This module accumulates them per tool call and reads
  the `text` value generated so far, so the table can show it as it is written.

  A preview is never a publication: the validated `final_result` and
  `narrate` events stay the only durable narration, and the table replaces the
  bubble with them. Other tools, and the human resolver's voice, never preview.
  """

  alias ExAgent.{Event, PubSub, Server}

  @previewed ~w(narrate final_result)

  @type t :: %{
          optional({pos_integer(), non_neg_integer()}) => %{
            name: String.t() | nil,
            buffer: binary(),
            sent: non_neg_integer()
          }
        }

  def new, do: %{}

  @doc "Run the beat and relay only its public tool argument previews."
  def chat(server, prompt, opts) do
    beat = opts[:deps].beat

    if opts[:stream_text] and beat[:human_declaration] in [nil, ""] do
      with {:ok, health} <- Server.health(server) do
        topic = Event.agent_topic(health.agent_id, health.namespace)
        pubsub = PubSub.normalize(:local)
        :ok = PubSub.subscribe(pubsub, topic)

        try do
          id = Ecto.UUID.generate()

          chat =
            Task.async(fn ->
              Server.chat(server, prompt, opts ++ [request_id: id, tool_call_deltas: true])
            end)

          receive_preview(chat, id, beat, new())
        after
          PubSub.unsubscribe(pubsub, topic)
        end
      end
    else
      Server.chat(server, prompt, opts)
    end
  end

  defp receive_preview(%Task{ref: ref} = task, id, beat, acc) do
    receive do
      {:exagent_event,
       %Event{request_id: ^id, parent_run_id: nil, type: :tool_call_delta, payload: delta}} ->
        {acc, fresh} = push(acc, delta)

        if fresh != "" do
          Phoenix.PubSub.broadcast(
            Dragonex.PubSub,
            "dragonex:game:#{beat.game_id}",
            {:text_delta, beat.game_id, beat.turn_id, beat.actor, fresh}
          )
        end

        receive_preview(task, id, beat, acc)

      {:exagent_event, %Event{}} ->
        receive_preview(task, id, beat, acc)

      {^ref, result} ->
        Process.demonitor(ref, [:flush])
        result

      {:DOWN, ^ref, :process, _, reason} ->
        {:error, {:crashed, reason}}
    end
  end

  @doc "Add one fragment; return the accumulator and the newly readable text."
  def push(acc, %{step: step, index: index, fragment: fragment} = delta) do
    key = {step, index}

    call =
      case delta do
        # A named delta opens a new call at this index.
        %{tool: name} when is_binary(name) -> %{name: name, buffer: "", sent: 0}
        _ -> Map.get(acc, key, %{name: nil, buffer: "", sent: 0})
      end

    if call.name in @previewed do
      call = %{call | buffer: call.buffer <> fragment}
      text = text_so_far(call.buffer)
      size = String.length(text)
      fresh = if size > call.sent, do: String.slice(text, call.sent, size - call.sent), else: ""
      {Map.put(acc, key, %{call | sent: max(size, call.sent)}), fresh}
    else
      {Map.put(acc, key, call), ""}
    end
  end

  @doc """
  The `text` string value as far as it has been generated, decoded. Works on
  an incomplete JSON object, with or without exAgent's `arguments` envelope.
  """
  def text_so_far(buffer) when is_binary(buffer) do
    case Regex.run(~r/"text"\s*:\s*"/u, buffer, return: :index) do
      [{start, length}] ->
        buffer
        |> binary_part(start + length, byte_size(buffer) - start - length)
        |> decode([])

      _ ->
        ""
    end
  end

  # Decode a JSON string body until its closing quote or the end of input.
  # An escape cut at the end is left for the next fragment.
  defp decode(<<?", _::binary>>, out), do: finish(out)

  defp decode(<<?\\, ?u, hex::binary-size(4), rest::binary>>, out) do
    case Integer.parse(hex, 16) do
      {code, ""} -> decode(rest, [<<code::utf8>> | out])
      _ -> finish(out)
    end
  end

  defp decode(<<?\\, ?u, _::binary>>, out), do: finish(out)
  defp decode(<<?\\, c, rest::binary>>, out), do: decode(rest, [escape(c) | out])
  defp decode(<<?\\>>, out), do: finish(out)
  defp decode(<<c::utf8, rest::binary>>, out), do: decode(rest, [<<c::utf8>> | out])
  # A multibyte character cut mid-way waits for its remaining bytes.
  defp decode(_partial, out), do: finish(out)

  defp finish(out), do: out |> Enum.reverse() |> IO.iodata_to_binary()

  defp escape(?n), do: "\n"
  defp escape(?t), do: "\t"
  defp escape(?r), do: ""
  defp escape(?b), do: ""
  defp escape(?f), do: ""
  defp escape(c), do: <<c>>
end
