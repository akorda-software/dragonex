defmodule Dragonex.Game.SessionState do
  @moduledoc """
  Required reads from a game's linked Session. Losing the Session interrupts
  the beat so recovery reloads the durable world and cursor together.
  """
  alias ExAgent.Session
  alias ExAgent.Session.SharedState

  def world!(%SharedState{} = handle), do: required!(SharedState.read(handle))
  def world!(session), do: required!(Session.read_state(session))
  def current!(session), do: required!(Session.current(session))

  defp required!({:ok, value}), do: value
  defp required!({:error, :unavailable}), do: exit(:session_unavailable)
end
