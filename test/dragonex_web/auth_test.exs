defmodule DragonexWeb.AuthTest do
  @moduledoc """
  Entrar y Crear cuenta: the sign-up form repeats the password and
  reports each mistake on its field, and Sign in with Google runs the OIDC
  code flow against a stubbed token endpoint (`config :dragonex, :google_http`).
  """

  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  import Phoenix.ConnTest

  alias Dragonex.Accounts
  alias Dragonex.Accounts.User
  alias Dragonex.Repo

  setup do
    Dragonex.Test.Sandbox.start_shared!()
    password_accounts = Accounts.password_accounts?()
    Application.put_env(:dragonex, :password_accounts, true)
    old = Map.new(~w(GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET), &{&1, System.get_env(&1)})
    Enum.each(old, fn {name, _} -> System.delete_env(name) end)

    on_exit(fn ->
      Application.put_env(:dragonex, :password_accounts, password_accounts)
      Application.delete_env(:dragonex, :google_http)

      Enum.each(old, fn {name, value} ->
        if value, do: System.put_env(name, value), else: System.delete_env(name)
      end)
    end)

    :ok
  end

  describe "Google-only accounts" do
    setup do
      google_env()
      params = %{signup("password123", "password123") | "email" => "legacy@example.test"}
      {:ok, legacy} = Accounts.register(params)
      password_session = post(build_conn(), "/login", params)
      Application.put_env(:dragonex, :password_accounts, false)
      %{params: params, legacy: legacy, password_session: password_session}
    end

    test "only Google sign-in is offered on the login screen and home" do
      login = html_response(get(build_conn(), "/login"), 200)
      assert login =~ ~s(href="/auth/google")
      assert login =~ "Entrar con Google"
      refute login =~ ~s(action="/login")
      refute login =~ ~s(type="password")
      refute login =~ ~s(type="email")
      refute login =~ "o con tu correo"
      refute login =~ "/register"
      refute html_response(get(build_conn(), "/"), 200) =~ "/register"
    end

    test "password endpoints decline new registrations and valid legacy credentials", %{
      params: params
    } do
      new_user = %{params | "email" => "other@example.test"}

      for conn <- [
            get(build_conn(), "/register"),
            post(build_conn(), "/register", new_user),
            post(build_conn(), "/login", new_user),
            post(build_conn(), "/login", params)
          ] do
        assert redirected_to(conn) == "/login"
        refute get_session(conn, "user_id")
      end

      refute Repo.get_by(User, email: new_user["email"])
      assert {:error, :invalid} = Accounts.authenticate(params["email"], params["password"])
    end

    test "verified Google sign-in keeps the legacy user id and disables earlier sessions", ctx do
      claims = %{"email" => " LEGACY@EXAMPLE.TEST ", "sub" => "claim"}
      conn = sign_in(claims)
      assert redirected_to(conn) == "/"
      assert get_session(conn, "user_id") == ctx.legacy.id
      assert Repo.get!(User, ctx.legacy.id).google_sub == "claim"

      other = sign_in(%{claims | "sub" => "other"})
      refute get_session(other, "user_id")
      assert Repo.get!(User, ctx.legacy.id).google_sub == "claim"

      assert get_session(sign_in(%{claims | "email" => "renamed@example.test"}), "user_id") ==
               ctx.legacy.id

      account = html_response(get(recycle(conn), "/cuenta"), 200)
      refute account =~ "/auth/google/link"
      refute account =~ ~s(name="password")
      denied = post(recycle(conn), "/auth/google/link", password: "password123")
      refute get_session(denied, "google_oauth")

      old_cookie = init_test_session(build_conn(), %{"user_id" => ctx.legacy.id})

      for previous <- [old_cookie, recycle(ctx.password_session)] do
        assert redirected_to(get(previous, "/cuenta")) == "/login"
      end
    end

    test "unverified email cannot claim the matching account", %{legacy: legacy} do
      for claim <- [false, "true"] do
        conn =
          sign_in(%{"email" => legacy.email, "sub" => "unverified", "email_verified" => claim})

        assert redirected_to(conn) == "/login"
        refute get_session(conn, "user_id")
        refute Repo.get!(User, legacy.id).google_sub
      end
    end

    test "a new verified email opens its own account and a different subject cannot claim it", %{
      legacy: legacy
    } do
      claims = %{"email" => "different@example.test", "sub" => "first"}
      id = get_session(sign_in(claims), "user_id")
      assert id && id != legacy.id
      refute Repo.get!(User, legacy.id).google_sub
      conn = sign_in(%{claims | "sub" => "second"})
      assert redirected_to(conn) == "/login"
      refute get_session(conn, "user_id")
      assert Repo.get!(User, id).google_sub == "first"
    end
  end

  describe "pages" do
    test "show the pixel wordmark and the Entrar / Crear cuenta tabs" do
      html = html_response(get(build_conn(), "/login"), 200)
      assert html =~ ~s(class="auth-mark" src="/assets/wordmark.svg")
      assert html =~ ~s(<a href="/login" class="is-current" aria-current="page">)
      refute html =~ "<h1>Dragonex</h1>"

      html = html_response(get(build_conn(), "/register"), 200)
      assert html =~ ~s(<a href="/register" class="is-current" aria-current="page">)
      assert html =~ ~s(name="password_confirmation")
    end

    test "offer Google only when the deployment has a client" do
      refute html_response(get(build_conn(), "/login"), 200) =~ "/auth/google"

      google_env()
      assert html_response(get(build_conn(), "/login"), 200) =~ ~s(href="/auth/google")
      assert html_response(get(build_conn(), "/register"), 200) =~ "Continuar con Google"
    end
  end

  describe "sign-up" do
    test "repeated password opens the account" do
      conn = post(build_conn(), "/register", signup("password123", "password123"))
      assert redirected_to(conn) == "/login"
      refute get_session(conn, "user_id")
      assert Repo.get_by(User, email: "nueva@dragonex.test")
    end

    test "new and duplicate registrations are indistinguishable and preserve the original login" do
      params = %{signup("password123", "password123") | "email" => "duplicate@example.test"}
      first = post(build_conn(), "/register", params)

      repeat =
        post(build_conn(), "/register", %{
          params
          | "password" => "different123",
            "password_confirmation" => "different123"
        })

      for conn <- [first, repeat] do
        assert redirected_to(conn) == "/login"
        refute get_session(conn, "user_id")
      end

      assert first.assigns.flash == repeat.assigns.flash
      assert {:ok, _} = Accounts.authenticate(params["email"], "password123")
    end

    test "a different repetition keeps the form and marks the field" do
      conn = post(build_conn(), "/register", signup("password123", "password124"))
      html = html_response(conn, 200)

      assert html =~ ~s(id="reg-password-confirmation-error")
      assert html =~ "las dos contraseñas no coinciden"
      assert html =~ ~s(value="nueva@dragonex.test")
      assert html =~ ~s(value="Nueva")
      refute Repo.get_by(User, email: "nueva@dragonex.test")
    end

    test "a missing repetition never matches" do
      params = Map.delete(signup("password123", "x"), "password_confirmation")
      conn = post(build_conn(), "/register", params)
      assert html_response(conn, 200) =~ ~s(id="reg-password-confirmation-error")
      refute Repo.get_by(User, email: "nueva@dragonex.test")
    end

    test "a blank adventurer name is a field error, not a crash" do
      params = %{signup("password123", "password123") | "display_name" => "  "}
      conn = post(build_conn(), "/register", params)
      assert html_response(conn, 200) =~ ~s(id="reg-name-error")
      refute Repo.get_by(User, email: "nueva@dragonex.test")
    end

    test "a failed login keeps the typed email" do
      params = %{"email" => "nadie@dragonex.test", "password" => "password123"}
      html = html_response(post(build_conn(), "/login", params), 200)
      assert html =~ "Email o contraseña incorrectos."
      assert html =~ ~s(value="nadie@dragonex.test")
    end
  end

  describe "Sign in with Google" do
    setup do
      google_env()
      :ok
    end

    test "sends the browser to Google with state, nonce and a PKCE challenge" do
      conn = get(build_conn(), "/auth/google")
      %URI{host: "accounts.google.com", query: query} = URI.parse(redirected_to(conn))
      q = URI.decode_query(query)
      secrets = get_session(conn, "google_oauth")

      assert q["client_id"] == "client-id.apps.googleusercontent.com"
      assert q["redirect_uri"] == DragonexWeb.Endpoint.url() <> "/auth/google/callback"
      assert q["scope"] == "openid email profile"
      assert q["state"] == secrets["state"]
      assert q["nonce"] == secrets["nonce"]
      assert q["code_challenge_method"] == "S256"

      assert q["code_challenge"] ==
               Base.url_encode64(:crypto.hash(:sha256, secrets["verifier"]), padding: false)
    end

    test "a new Google player gets an account without password" do
      conn = sign_in(%{"sub" => "g-1", "email" => "Ana@Example.TEST", "name" => "Ana Prueba"})

      assert redirected_to(conn) == "/"
      user = Repo.get_by(User, google_sub: "g-1")

      assert %User{email: "ana@example.test", display_name: "Ana Prueba", password_hash: nil} =
               user

      assert get_session(conn, "user_id") == user.id
      assert get_session(conn, "google_oauth") == nil
      assert Accounts.authenticate("ana@example.test", "") == {:error, :invalid}

      # The second visit finds the same account by its Google id.
      conn = sign_in(%{"sub" => "g-1", "email" => "otro@example.test", "name" => "Ana"})
      assert get_session(conn, "user_id") == user.id
    end

    test "a verified email cannot take over a password account" do
      {:ok, user} =
        Accounts.register(%{
          email: "bea@dragonex.test",
          password: "password123",
          display_name: "Bea"
        })

      conn = sign_in(%{"sub" => "g-2", "email" => "bea@dragonex.test"})
      assert redirected_to(conn) == "/login"
      refute get_session(conn, "user_id")
      refute Repo.get!(User, user.id).google_sub
      assert {:ok, _} = Accounts.authenticate("bea@dragonex.test", "password123")
    end

    test "a second subject cannot replace the original subject" do
      claims = %{"email" => "same@example.test", "sub" => "original"}
      id = get_session(sign_in(claims), "user_id")
      other = sign_in(%{claims | "sub" => "other"})
      refute get_session(other, "user_id")
      assert Repo.get!(User, id).google_sub == "original"
      assert get_session(sign_in(claims), "user_id") == id
    end

    test "linking requires a local password and matching verified identity" do
      params = signup("password123", "password123")
      post(build_conn(), "/register", params)
      conn = post(build_conn(), "/login", params)
      id = get_session(conn, "user_id")
      denied = post(recycle(conn), "/auth/google/link", password: "wrong")
      refute get_session(denied, "google_oauth")

      start = fn -> post(recycle(conn), "/auth/google/link", password: "password123") end
      complete(start.(), %{"email" => "other@example.test", "sub" => "other"}, :none)

      complete(
        start.(),
        %{"email" => "nueva@dragonex.test", "sub" => "other", "email_verified" => "true"},
        :none
      )

      refute Repo.get!(User, id).google_sub
      complete(start.(), %{"email" => "nueva@dragonex.test", "sub" => "confirmed"}, :none)
      assert Repo.get!(User, id).google_sub == "confirmed"

      assert get_session(
               sign_in(%{"sub" => "confirmed", "email" => "new@example.test"}),
               "user_id"
             ) == id
    end

    test "an unverified email neither joins nor opens an account" do
      conn = sign_in(%{"sub" => "g-3", "email" => "cai@dragonex.test", "email_verified" => false})

      assert redirected_to(conn) == "/login"
      assert get_session(conn, "user_id") == nil
      refute Repo.get_by(User, google_sub: "g-3")
    end

    test "a forged state, a foreign token or a wrong nonce log nobody in" do
      for {tamper, claims} <- [
            {:state, %{}},
            {:none, %{"aud" => "someone-else"}},
            {:none, %{"nonce" => "replayed"}},
            {:none, %{"exp" => System.os_time(:second) - 10}}
          ] do
        conn =
          sign_in(Map.merge(%{"sub" => "g-4", "email" => "dan@example.test"}, claims), tamper)

        assert redirected_to(conn) == "/login"
        assert get_session(conn, "user_id") == nil
      end

      refute Repo.get_by(User, google_sub: "g-4")
    end
  end

  defp signup(password, confirmation) do
    %{
      "display_name" => "Nueva",
      "email" => "nueva@dragonex.test",
      "password" => password,
      "password_confirmation" => confirmation
    }
  end

  defp google_env do
    System.put_env("GOOGLE_CLIENT_ID", "client-id.apps.googleusercontent.com")
    System.put_env("GOOGLE_CLIENT_SECRET", "client-secret")
  end

  # Goes to Google, then comes back with a code that the stubbed token
  # endpoint trades for an ID token carrying `claims` over the defaults.
  defp sign_in(claims, tamper \\ :none) do
    complete(get(build_conn(), "/auth/google"), claims, tamper)
  end

  defp complete(conn, claims, tamper) do
    secrets = get_session(conn, "google_oauth")
    test_pid = self()

    Application.put_env(:dragonex, :google_http,
      plug: fn token_conn ->
        {:ok, body, token_conn} = Plug.Conn.read_body(token_conn)
        send(test_pid, {:token_request, URI.decode_query(body)})

        defaults = %{
          "iss" => "https://accounts.google.com",
          "aud" => "client-id.apps.googleusercontent.com",
          "exp" => System.os_time(:second) + 300,
          "nonce" => secrets["nonce"],
          "email_verified" => true
        }

        Req.Test.json(token_conn, %{"id_token" => id_token(Map.merge(defaults, claims))})
      end
    )

    state = if tamper == :state, do: "forged", else: secrets["state"]
    conn = get(recycle(conn), "/auth/google/callback", %{"code" => "the-code", "state" => state})

    if tamper == :none do
      assert_received {:token_request, %{"code" => "the-code", "code_verifier" => verifier}}
      assert verifier == secrets["verifier"]
    end

    conn
  end

  defp id_token(claims) do
    part = &Base.url_encode64(Jason.encode!(&1), padding: false)
    part.(%{"alg" => "RS256"}) <> "." <> part.(claims) <> ".signature"
  end
end
