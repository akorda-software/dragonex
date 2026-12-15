defmodule DragonexWeb.RequestLimitsTest do
  use DragonexWeb.ConnCase, async: false
  alias Dragonex.RateLimiter
  alias DragonexWeb.RequestLimits
  @moduletag :capture_log

  test "an email bucket spans client addresses and expires on the clock boundary" do
    time = :atomics.new(1, [])

    limiter =
      start_supervised!({RateLimiter, name: __MODULE__, clock: fn -> :atomics.get(time, 1) end})

    for n <- 1..10 do
      assert :ok == RateLimiter.check(:login, n, " SAME@Example.test ", limiter)
    end

    assert {:error, {:rate_limited, 300}} ==
             RateLimiter.check(:login, 11, "same@example.test", limiter)

    :atomics.put(time, 1, 300)
    assert :ok == RateLimiter.check(:login, 11, "same@example.test", limiter)
  end

  test "only configured peers can supply the rightmost untrusted address" do
    previous = Application.fetch_env!(:dragonex, :trusted_proxy_ips)
    on_exit(fn -> Application.put_env(:dragonex, :trusted_proxy_ips, previous) end)
    proxy = {192, 0, 2, 1}
    client = {203, 0, 113, 1}
    Application.put_env(:dragonex, :trusted_proxy_ips, [proxy, {192, 0, 2, 2}])
    headers = [{"x-forwarded-for", "198.51.100.1, 203.0.113.1, 192.0.2.2"}]
    assert RequestLimits.client_ip(proxy, headers) == client
    assert RequestLimits.client_ip(client, headers) == client
    assert RequestLimits.client_ip(proxy, headers ++ headers) == proxy
    assert RequestLimits.client_ip(proxy, [{"x-forwarded-for", "bad"}]) == proxy
  end

  test "a CIDR range trusts every proxy on that subnet and nothing outside it" do
    previous = Application.fetch_env!(:dragonex, :trusted_proxy_ips)
    on_exit(fn -> Application.put_env(:dragonex, :trusted_proxy_ips, previous) end)

    Application.put_env(:dragonex, :trusted_proxy_ips, [
      {{10, 0, 1, 0}, 24},
      {{0xFD00, 0, 0, 0, 0, 0, 0, 0}, 8}
    ])

    headers = [{"x-forwarded-for", "203.0.113.7"}]

    assert RequestLimits.client_ip({10, 0, 1, 42}, headers) == {203, 0, 113, 7}
    assert RequestLimits.client_ip({10, 0, 2, 42}, headers) == {10, 0, 2, 42}
    assert RequestLimits.client_ip({0xFD12, 0, 0, 0, 0, 0, 0, 1}, headers) == {203, 0, 113, 7}
    refute RequestLimits.trusted?({10, 0, 1, 42}, [{{0xFD00, 0, 0, 0, 0, 0, 0, 0}, 8}])
    assert RequestLimits.trusted?({192, 0, 2, 9}, [{{0, 0, 0, 0}, 0}])
  end

  test "signup, password, Google initiation and callback reject before doing work" do
    for {action, method, path, limit} <- [
          {:register, :post, "/register", 20},
          {:login, :post, "/login", 60},
          {:google_start, :get, "/auth/google", 60},
          {:google_callback, :get, "/auth/google/callback", 60}
        ] do
      ip = {192, 0, 2, limit}
      for _ <- 1..limit, do: assert(:ok == RateLimiter.check(action, ip, nil))
      conn = %{build_conn() | remote_ip: ip}
      conn = dispatch(conn, @endpoint, method, path, %{})
      assert conn.status == 429
      assert [seconds] = get_resp_header(conn, "retry-after")
      assert String.to_integer(seconds) > 0
    end
  end
end
