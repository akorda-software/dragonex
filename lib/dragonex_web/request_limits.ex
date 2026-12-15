defmodule DragonexWeb.RequestLimits do
  @moduledoc false
  import Plug.Conn
  import Phoenix.LiveView, only: [attach_hook: 4, get_connect_info: 2, put_flash: 3]
  use Gettext, backend: Dragonex.Gettext
  alias Dragonex.RateLimiter
  alias DragonexWeb.{AccountLive, GameLive}

  def init(action), do: action

  def call(conn, action) do
    email =
      case {action, conn.request_path} do
        {:login, "/auth/google/link"} -> conn.assigns.current_user.email
        {action, _} when action in [:login, :register] -> conn.params["email"]
        _ -> nil
      end

    case check(conn, action, email) do
      :ok -> conn
      {:error, {:rate_limited, seconds}} -> reject(conn, seconds)
    end
  end

  def check(conn, action, email) do
    RateLimiter.check(action, client_ip(conn.remote_ip, conn.req_headers), email)
  end

  def reject(conn, seconds) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(seconds))
    |> send_resp(429, message())
    |> halt()
  end

  # Walk from the TCP peer towards the client, stopping at the first peer
  # outside the configured proxies. Malformed/duplicate headers fall back to
  # the transport peer. Only an authenticated network hop may supply addresses.
  def client_ip(peer, headers) do
    trusted = Application.get_env(:dragonex, :trusted_proxy_ips, [])

    with true <- trusted?(peer, trusted),
         [value] <- for({k, v} <- headers, k == "x-forwarded-for", do: v),
         true <- byte_size(value) <= 1024 do
      value
      |> String.split(",")
      |> Enum.reverse()
      |> Enum.reduce_while(peer, fn part, current ->
        if trusted?(current, trusted) do
          case :inet.parse_strict_address(part |> String.trim() |> String.to_charlist()) do
            {:ok, ip} -> {:cont, ip}
            _ -> {:halt, peer}
          end
        else
          {:halt, current}
        end
      end)
    else
      _ -> peer
    end
  end

  # Entries are exact addresses or `{network, prefix_bits}` ranges.
  @doc false
  def trusted?(ip, trusted) when is_tuple(ip) do
    Enum.any?(trusted, fn
      {net, bits} when is_tuple(net) and tuple_size(net) == tuple_size(ip) ->
        width = if tuple_size(ip) == 4, do: 32, else: 128
        shift = width - bits
        Bitwise.bsr(to_int(ip), shift) == Bitwise.bsr(to_int(net), shift)

      exact ->
        exact == ip
    end)
  end

  def trusted?(_ip, _trusted), do: false

  defp to_int(ip) do
    size = if tuple_size(ip) == 4, do: 8, else: 16
    ip |> Tuple.to_list() |> Enum.reduce(0, &(Bitwise.bsl(&2, size) + &1))
  end

  def on_mount(:default, _, _, socket) do
    peer = get_connect_info(socket, :peer_data) || %{}
    ip = client_ip(peer[:address], get_connect_info(socket, :x_headers) || [])

    {:cont,
     attach_hook(socket, :request_limits, :handle_event, fn event, _, socket ->
       action = action(socket.view, event, socket.assigns)

       if action && RateLimiter.check(action, ip, socket.assigns.current_user.email) != :ok do
         {:halt, put_flash(socket, :error, message())}
       else
         {:cont, socket}
       end
     end)}
  end

  defp action(AccountLive, "save_key", _), do: :key_check
  defp action(AccountLive, "change_password", _), do: :login
  defp action(GameLive.New, "next", %{step: :characters}), do: :create_game

  defp action(GameLive.Show, event, _) when event in ~w(start_game declare resume toggle_auto),
    do: :game_action

  defp action(GameLive.Show, event, _)
       when event in ~w(open_settings settings_refresh_models settings_select_source settings_apply),
       do: :model_settings

  defp action(_, _, _), do: nil

  defp message,
    do: dgettext("ui", "Has hecho demasiados intentos. Espera un momento y vuelve a intentarlo.")
end
