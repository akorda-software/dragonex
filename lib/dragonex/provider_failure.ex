defmodule Dragonex.ProviderFailure do
  @moduledoc """
  Public diagnostics for a model failure. The original error can contain
  credentials, request messages and response bodies. Only typed fields cross
  the logging and persistence boundary.
  """

  def describe(reason, turn_id) do
    {category, status, id} = classify(reason)

    %{category: category, http_status: status, correlation_id: id || turn_id}
    |> put_reason(typed_reason(reason))
  end

  # Only an atom (or a pair of atoms) crosses the boundary: enough to tell an
  # invalid tool-argument envelope from a step limit, never request content.
  defp typed_reason({:model_request_failed, %ExAgent.RequestError{reason: reason}}),
    do: atomic(reason)

  defp typed_reason({tag, %{__struct__: module}}) when is_atom(tag),
    do: {tag, module}

  defp typed_reason({:tool_retries_exhausted, tool, _}) when is_binary(tool),
    do: {:tool_retries_exhausted, tool}

  defp typed_reason(reason), do: atomic(reason)

  defp atomic(reason) when is_atom(reason), do: reason
  defp atomic({a, b} = reason) when is_atom(a) and is_atom(b), do: reason
  defp atomic({a, _}) when is_atom(a), do: a
  defp atomic(%{type: type}) when is_atom(type), do: type
  defp atomic(_), do: nil

  defp put_reason(map, nil), do: map
  defp put_reason(map, reason) when is_atom(reason), do: Map.put(map, :reason, to_string(reason))
  defp put_reason(map, reason), do: Map.put(map, :reason, inspect(reason))

  defp classify({:model_request_failed, %ExAgent.RequestError{} = error}) do
    status = if error.status in 100..599, do: error.status
    {category(status, error.reason), status, request_id(error)}
  end

  defp classify({:crashed, _}), do: {:engine_error, nil, nil}

  # r10 B #149: a tool exhausting its retries was published as provider_error,
  # sending the reader after the provider for a model protocol failure.
  defp classify({:tool_retries_exhausted, _, _}), do: {:retries_exhausted, nil, nil}

  defp classify({kind, _}) when kind in [:output_retries_exhausted, :unexpected_model_behavior],
    do: {:retries_exhausted, nil, nil}

  defp classify(_), do: {:provider_error, nil, nil}

  defp category(429, _), do: :rate_limited
  defp category(status, _) when status in [401, 403], do: :auth
  defp category(status, _) when status in [408, 504], do: :timeout
  defp category(status, _) when status in 500..599, do: :overloaded
  defp category(status, _) when status in 400..499, do: :invalid_request

  defp category(_, reason) when reason in [:timeout, {:timeout, :receive}, {:timeout, :total}],
    do: :timeout

  defp category(_, reason) when reason in [:invalid_tool_arguments, :context_overflow],
    do: :invalid_request

  defp category(_, _), do: :provider_error

  defp request_id(error) do
    details = error.details
    headers = field(details, :headers)

    id =
      field(details, :request_id) || header(headers, "request-id") ||
        header(headers, "x-request-id") || field(error.body, :request_id)

    if is_binary(id) and byte_size(id) in 1..96 and Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, id),
      do: id
  end

  defp field(map, key) when is_map(map),
    do: Map.get(map, key) || Map.get(map, Atom.to_string(key))

  defp field(_, _), do: nil

  defp header(headers, name) when is_map(headers) do
    case Map.get(headers, name) do
      [value] -> value
      value -> value
    end
  end

  defp header(headers, name) when is_list(headers) do
    case List.keyfind(headers, name, 0) do
      {^name, value} -> value
      _ -> nil
    end
  end

  defp header(_, _), do: nil
end
