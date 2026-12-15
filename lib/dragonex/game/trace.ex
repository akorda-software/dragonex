defmodule Dragonex.Game.Trace do
  @moduledoc """
  Development aid: with `DRAGONEX_TRACE_DIR` set, append every participant
  beat's exchange (prompt, the model's tool calls and the tool returns) to
  `<dir>/<game_id>.log`, so a playtest failure can be read instead of guessed.

  Off by default and never enabled in production: the log holds the table's
  full model conversation.
  """

  alias ExAgent.Message.{Request, Response}

  @doc "Record the run result for `participant` and return it unchanged."
  def record(result, game_id, participant, prompt) do
    case System.get_env("DRAGONEX_TRACE_DIR") do
      dir when is_binary(dir) and dir != "" -> write(dir, game_id, participant, prompt, result)
      _ -> :ok
    end

    result
  end

  defp write(dir, game_id, participant, prompt, result) do
    {status, messages} =
      case result do
        {:ok, %{new_messages: messages}} -> {"ok", messages}
        {:error, %ExAgent.RunError{partial: %{new_messages: m}} = e} -> {inspect(e.reason), m}
        {:error, reason} -> {inspect(reason, limit: 20), []}
        other -> {inspect(other, limit: 20), []}
      end

    body =
      [
        "\n===== #{DateTime.utc_now() |> DateTime.to_time()} #{participant} → #{status}\n",
        "PROMPT: ",
        to_string(prompt),
        "\n"
        | Enum.map(messages || [], &render/1)
      ]

    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "#{game_id}.log"), body, [:append])
  rescue
    _ -> :ok
  end

  defp render(%Response{} = response) do
    Enum.map(response.parts, fn part ->
      ["  ← ", inspect(part, limit: 50, printable_limit: 2_000), "\n"]
    end)
  end

  defp render(%Request{} = request) do
    Enum.map(request.parts, fn part ->
      ["  → ", inspect(part, limit: 50, printable_limit: 2_000), "\n"]
    end)
  end

  defp render(other), do: ["  · ", inspect(other, limit: 20), "\n"]
end
