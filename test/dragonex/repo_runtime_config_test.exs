defmodule Dragonex.RepoRuntimeConfigTest do
  use ExUnit.Case, async: false

  @runtime Path.expand("../../config/runtime.exs", __DIR__)

  setup do
    environment = System.get_env()
    System.delete_env("DB_TEST_NAME")

    on_exit(fn ->
      System.get_env()
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(environment, &1))
      |> Enum.each(&System.delete_env/1)

      System.put_env(environment)
    end)

    :ok
  end

  test "test runtime ignores the development database even when DB_NAME is inherited" do
    System.put_env("DB_NAME", "dragonex_quality_dev")
    assert database(:test) == "dragonex_test"
  end

  test "a custom test database uses its own explicit setting" do
    System.put_env("DB_NAME", "dragonex_quality_dev")
    System.put_env("DB_TEST_NAME", "dragonex_quality_test")
    assert database(:test) == "dragonex_quality_test"
  end

  test "development keeps DB_NAME and ignores the test-only override" do
    System.put_env("DB_NAME", "dragonex_quality_dev")
    System.put_env("DB_TEST_NAME", "dragonex_quality_test")
    assert database(:dev) == "dragonex_quality_dev"
  end

  test "production requires its public hostname and a full length secret before startup" do
    System.put_env("DRAGONEX_PASSWORD_ACCOUNTS", "true")
    System.put_env("DATABASE_URL", "ecto://user:pass@localhost/db")
    System.put_env("SECRET_KEY_BASE", String.duplicate("x", 64))
    System.delete_env("PHX_HOST")

    assert_raise System.EnvError, ~r/PHX_HOST/, fn ->
      Config.Reader.read!(@runtime, env: :prod)
    end

    System.put_env("PHX_HOST", "test.example")
    config = Config.Reader.read!(@runtime, env: :prod)[:dragonex][DragonexWeb.Endpoint]
    assert config[:url] == [host: "test.example", port: 443, scheme: "https"]
    System.put_env("SECRET_KEY_BASE", "short")

    assert_raise RuntimeError, ~r/SECRET_KEY_BASE/, fn ->
      Config.Reader.read!(@runtime, env: :prod)
    end
  end

  test "production requires a Google client unless password accounts are explicitly enabled" do
    System.put_env("DATABASE_URL", "ecto://user:pass@localhost/db")
    System.put_env("SECRET_KEY_BASE", String.duplicate("x", 64))
    System.put_env("PHX_HOST", "test.example")
    System.delete_env("GOOGLE_CLIENT_ID")
    System.delete_env("GOOGLE_CLIENT_SECRET")
    System.delete_env("DRAGONEX_PASSWORD_ACCOUNTS")
    read_config = fn -> Config.Reader.read!(@runtime, env: :prod)[:dragonex] end

    assert_raise RuntimeError, ~r/GOOGLE_CLIENT_ID.*DRAGONEX_PASSWORD_ACCOUNTS=true/, read_config
    System.put_env("DRAGONEX_PASSWORD_ACCOUNTS", "false")
    assert_raise RuntimeError, ~r/No sign-in method/, read_config
    System.put_env("DRAGONEX_PASSWORD_ACCOUNTS", "true")
    assert read_config.()[:password_accounts] == true

    System.put_env("GOOGLE_CLIENT_ID", "client-id")
    assert_raise RuntimeError, ~r/configured together/, read_config
    System.put_env("GOOGLE_CLIENT_SECRET", "client-secret")
    System.delete_env("DRAGONEX_PASSWORD_ACCOUNTS")
    assert read_config.()[:password_accounts] == false
  end

  test "production uses Secure cookies and HSTS behind its TLS terminator" do
    config =
      Config.Reader.read!(Path.expand("../../config/prod.exs", __DIR__), env: :prod)[:dragonex]

    assert config[:secure_session_cookie]
    ssl = Plug.SSL.init(config[DragonexWeb.Endpoint][:force_ssl])
    http = Plug.Test.conn(:get, "http://example.test/login")
    assert Plug.SSL.call(http, ssl).status == 301
    https = http |> Plug.Conn.put_req_header("x-forwarded-proto", "https") |> Plug.SSL.call(ssl)
    assert Plug.Conn.get_resp_header(https, "strict-transport-security") != []
  end

  defp database(env) do
    @runtime
    |> Config.Reader.read!(env: env, target: :host)
    |> Keyword.fetch!(:dragonex)
    |> Keyword.fetch!(Dragonex.Repo)
    |> Keyword.fetch!(:database)
  end
end
