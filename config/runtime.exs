import Config

# Solo en dev/test: carga las variables de .env.dev en el entorno del sistema
# para que System.get_env funcione en runtime sin tener que hacer `source .env.dev`.
# runtime.exs se evalúa cuando las dependencias ya están cargadas (a diferencia
# de dev.exs), por lo que Dotenvy está disponible aquí. Los valores ya presentes
# en el entorno real tienen prioridad sobre el .env.dev.
if config_env() in [:dev, :test] do
  case Dotenvy.source([".env.dev", System.get_env()]) do
    {:ok, vars} -> System.put_env(vars)
    {:error, _reason} -> :ok
  end

  # Override de DB desde entorno (p.ej. dentro de compose.dev.yml: DB_HOST=postgres,
  # o en host: DB_PORT=5455 vía .env.dev). Defaults que no cambian el flujo por defecto.
  # .env.dev names the database used by the live application. Tests must not
  # inherit that database, even through bin/dev or an exported DB_NAME.
  database =
    if config_env() == :test,
      do: System.get_env("DB_TEST_NAME", "dragonex_test"),
      else: System.get_env("DB_NAME", "dragonex_dev")

  config :dragonex, Dragonex.Repo,
    hostname: System.get_env("DB_HOST", "127.0.0.1"),
    port: String.to_integer(System.get_env("DB_PORT", "5432")),
    username: System.get_env("DB_USER", "postgres"),
    password: System.get_env("DB_PASS", "postgres"),
    database: database
end

# Exact addresses or CIDR ranges ("10.0.1.0/24"): a container proxy on an
# overlay network can change address between restarts, its subnet does not.
trusted_proxy_ips =
  for entry <- String.split(System.get_env("TRUSTED_PROXY_IPS", ""), ",", trim: true) do
    {address, prefix} =
      case String.split(String.trim(entry), "/") do
        [address] -> {address, nil}
        [address, prefix] -> {address, Integer.parse(prefix)}
        _ -> {"", nil}
      end

    case {:inet.parse_strict_address(String.to_charlist(address)), prefix} do
      {{:ok, ip}, nil} ->
        ip

      {{:ok, ip}, {bits, ""}} when bits in 0..32 or (tuple_size(ip) == 8 and bits in 0..128) ->
        {ip, bits}

      _ ->
        raise "TRUSTED_PROXY_IPS must be a comma-separated list of IP addresses or CIDR ranges"
    end
  end

config :dragonex, :trusted_proxy_ips, trusted_proxy_ips

if config_env() == :dev do
  {:ok, bind_ip} =
    System.get_env("PHX_BIND_IP", "127.0.0.1") |> to_charlist() |> :inet.parse_address()

  config :dragonex, DragonexWeb.Endpoint,
    http: [ip: bind_ip, port: String.to_integer(System.get_env("PORT", "4000"))]
end

# --- Producción (release) -----------------------------------------------------
# La plataforma de despliegue proporciona las variables de entorno.
if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      Ejemplo: ecto://USER:PASS@HOST:5432/DB
      """

  maybe_ipv6 =
    if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :dragonex, Dragonex.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      Genera uno con: mix phx.gen.secret
      """

  if byte_size(secret_key_base) < 64, do: raise("SECRET_KEY_BASE must be at least 64 bytes")

  host = System.fetch_env!("PHX_HOST")

  if String.trim(host) == "" or String.contains?(host, ["/", " ", "@", "?", "#"]),
    do: raise("PHX_HOST must contain the public hostname")

  if String.trim(database_url) == "", do: raise("DATABASE_URL cannot be empty")
  port = String.to_integer(System.get_env("PORT") || "4000")
  unless port in 1..65535, do: raise("PORT must be between 1 and 65535")

  password_accounts = System.get_env("DRAGONEX_PASSWORD_ACCOUNTS") == "true"
  google_id? = String.trim(System.get_env("GOOGLE_CLIENT_ID", "")) != ""
  google_secret? = String.trim(System.get_env("GOOGLE_CLIENT_SECRET", "")) != ""

  if google_id? != google_secret?,
    do: raise("GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET must be configured together")

  unless password_accounts or google_id? do
    raise "No sign-in method configured. Set GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET or enable DRAGONEX_PASSWORD_ACCOUNTS=true."
  end

  config :dragonex, :password_accounts, password_accounts

  # LiveView signing salt: prefer an explicit env var; otherwise derive a stable,
  # deploy-specific salt from the secret key base. This avoids shipping the
  # public dev default ("dragonexdevsigningsalt0123") to production.
  lv_signing_salt =
    System.get_env("LIVE_VIEW_SIGNING_SALT") ||
      :crypto.mac(:hmac, :sha256, secret_key_base, "dragonex live view v1")
      |> Base.url_encode64(padding: false)

  config :dragonex, DragonexWeb.Endpoint,
    server: System.get_env("PHX_SERVER") == "true",
    url: [host: host, port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0}, port: port],
    secret_key_base: secret_key_base,
    live_view: [signing_salt: lv_signing_salt]
end
