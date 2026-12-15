import Config

# Configuración de compilación para producción. La configuración dinámica
# (DATABASE_URL, SECRET_KEY_BASE, PHX_HOST, puerto...) se resuelve en
# runtime.exs a partir de las variables de entorno de la plataforma de despliegue.

config :logger, level: :info
config :dragonex, :secure_session_cookie, true
config :dragonex, DragonexWeb.Endpoint, force_ssl: [rewrite_on: [:x_forwarded_proto], exclude: []]

if System.get_env("PHX_SERVER") do
  config :dragonex, DragonexWeb.Endpoint, server: true
end
