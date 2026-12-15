defmodule DragonexWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  import DragonexWeb.UserAuth

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(DragonexWeb.Locale)
    plug(:fetch_live_flash)
    plug(:put_root_layout, {DragonexWeb.Layouts, :root})
    plug(:secure_headers)
    plug(:protect_from_forgery)
    plug(:fetch_current_user)
  end

  defp secure_headers(conn, _) do
    nonce = :crypto.strong_rand_bytes(18) |> Base.encode64()

    policy =
      "default-src 'self'; base-uri 'none'; frame-ancestors 'none'; object-src 'none'; " <>
        "script-src 'self' 'nonce-#{nonce}' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; " <>
        "img-src 'self' data: blob:; font-src 'self'; connect-src 'self'; form-action 'self' https://accounts.google.com"

    conn
    |> assign(:csp_nonce, nonce)
    |> put_secure_browser_headers(%{"content-security-policy" => policy})
  end

  pipeline :auth do
    plug(:require_login)
  end

  scope "/", DragonexWeb do
    pipe_through(:browser)

    # Auth (public)
    get("/register", UserSessionController, :register_form)
    post("/register", UserSessionController, :register)
    get("/login", UserSessionController, :login_form)
    post("/login", UserSessionController, :login)
    delete("/logout", UserSessionController, :logout)
    get("/auth/google", GoogleAuthController, :request)
    get("/auth/google/callback", GoogleAuthController, :callback)

    # Interface language (ES | EN switch of the top bar)
    post("/locale/:locale", LocaleController, :update)

    live_session :public,
      on_mount: [DragonexWeb.Locale, {DragonexWeb.UserAuth, :mount_current}] do
      live("/", GameLive.Index, :index)
    end

    scope "/" do
      pipe_through(:auth)

      post("/auth/google/link", GoogleAuthController, :link)

      live_session :authed,
        on_mount: [
          DragonexWeb.Locale,
          {DragonexWeb.UserAuth, :ensure_authed},
          DragonexWeb.RequestLimits
        ] do
        live("/heroes", HeroLive.Index, :index)
        live("/heroes/new", HeroLive.New, :new)
        live("/heroes/:id/edit", HeroLive.New, :edit)
        live("/heroes/:id/level-up", HeroLive.LevelUp, :level_up)
        live("/heroes/:id", HeroLive.Show, :show)
        live("/mi-contenido", CustomContentLive, :index)
        live("/cuenta", AccountLive, :keys)
        live("/cuenta/claves", AccountLive, :keys)
        live("/cuenta/perfil", AccountLive, :profile)
        live("/games/new", GameLive.New, :new)
        live("/games/:game_id", GameLive.Show, :show)
      end
    end
  end
end
