defmodule DragonexWeb.AccountLiveTest do
  @moduledoc """
  Tu cuenta: a player's own AI keys are checked with the provider,
  saved sealed and only ever shown by their last characters.
  """

  use DragonexWeb.ConnCase, async: false
  @moduletag :capture_log

  alias Dragonex.Accounts

  setup do
    Dragonex.Test.Sandbox.start_shared!()

    {:ok, user} =
      Accounts.register(%{
        email: "cuenta-#{Ecto.UUID.generate()}@dragonex.test",
        password: "password123",
        display_name: "Cuentas"
      })

    Application.put_env(:dragonex, :ai_http, plug: &stub/1)
    on_exit(fn -> Application.delete_env(:dragonex, :ai_http) end)

    conn = build_conn() |> Plug.Test.init_test_session(%{}) |> DragonexWeb.UserAuth.log_in(user)
    %{conn: conn, user: user}
  end

  test "lists every provider with a link to get a key", %{conn: conn} do
    {:ok, view, _} = live(conn, "/cuenta")

    for id <- Dragonex.AIProviders.ids(),
        do: assert(has_element?(view, "#key-form-#{id}"))

    assert has_element?(
             view,
             "#key-anthropic a[href='https://console.anthropic.com/settings/keys']"
           )
  end

  test "logging out is on the page too (phones hide it in the header)", %{conn: conn} do
    {:ok, view, _} = live(conn, "/cuenta")

    assert has_element?(
             view,
             "form.account-logout[action='/logout'] input[name=_method][value=delete]"
           )

    assert has_element?(view, "form.account-logout input[name=_csrf_token]")
  end

  test "a working key is saved and only its hint is shown", %{conn: conn, user: user} do
    {:ok, view, _} = live(conn, "/cuenta")

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        view
        |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-good-key-abcd")
        |> render_submit()
      end)

    refute log =~ "sk-good-key-abcd"

    for field <-
          ~w(key api_key provider_api_key code state token password client_secret authorization) do
      assert Phoenix.Logger.filter_values(%{field => "sentinel"}) == %{field => "[FILTERED]"}
    end

    eventually(fn -> has_element?(view, "#key-openai .key-saved", "abcd") end)
    assert has_element?(view, "#key-openai [role=status]")
    refute render(view) =~ "sk-good-key-abcd"
    assert Accounts.api_key(user.id, "openai") == {:ok, "sk-good-key-abcd"}
  end

  test "key check quota blocks a new provider call across LiveView mounts", %{
    conn: conn,
    user: user
  } do
    for _ <- 1..10,
        do: assert(:ok == Dragonex.RateLimiter.check(:key_check, :fixture, user.email))

    {:ok, view, _} = live(conn, "/cuenta")

    html =
      view
      |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-good-key-abcd")
      |> render_submit()

    assert html =~ "demasiados intentos"
    assert Accounts.list_api_keys(user) == []
  end

  test "malformed credentials never reach the provider", %{conn: conn} do
    parent = self()

    Application.put_env(:dragonex, :ai_http,
      plug: fn c ->
        send(parent, :provider_called)
        stub(c)
      end
    )

    {:ok, view, _} = live(conn, "/cuenta")

    html =
      render_submit(view, "save_key", %{
        "provider" => "openai",
        "provider_api_key" => "invalid\nheader"
      })

    assert html =~ "Eso no parece una clave"
    refute_received :provider_called
  end

  test "a key the provider rejects is not saved", %{conn: conn, user: user} do
    {:ok, view, _} = live(conn, "/cuenta")

    view
    |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-bad-key-0000")
    |> render_submit()

    eventually(fn -> has_element?(view, "#key-error-openai", "no acepta esta clave") end)
    assert Accounts.list_api_keys(user) == []
  end

  test "a saved key can be removed", %{conn: conn, user: user} do
    :ok = Accounts.put_api_key(user, "anthropic", "sk-ant-saved-7777")
    {:ok, view, _} = live(conn, "/cuenta")
    assert has_element?(view, "#key-anthropic .key-saved", "7777")

    view |> element("#key-anthropic button", "Quitar") |> render_click()
    refute has_element?(view, "#key-anthropic .key-saved")
    assert Accounts.api_key(user.id, "anthropic") == :error
  end

  test "removing a key cancels its replacement without affecting a newer check", ctx do
    %{conn: conn, user: user} = ctx
    :ok = Accounts.put_api_key(user, "openai", "sk-original-key-1111")
    block_key_checks()
    {:ok, view, _} = live(conn, "/cuenta")

    view
    |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-cancelled-key-2222")
    |> render_submit()

    first = pending_check()
    view |> element("#key-openai button", "Quitar") |> render_click()
    refute has_element?(view, "#key-openai .key-saved")
    assert Accounts.api_key(user.id, "openai") == :error

    view
    |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-current-key-3333")
    |> render_submit()

    second = pending_check()
    release_check(first)
    assert has_element?(view, "#key-form-openai button[disabled]", "Comprobando")
    assert Accounts.api_key(user.id, "openai") == :error
    refute has_element?(view, "#key-openai .key-saved")

    :ok = :sys.suspend(view.pid)

    try do
      release_check(second)
      {:messages, messages} = Process.info(view.pid, :messages)
      assert Enum.any?(messages, &match?({:key_checked, _, "openai", {:ok, _}}, &1))
      refute inspect(messages) =~ "sk-current-key-3333"
    after
      :sys.resume(view.pid)
    end

    eventually(fn -> has_element?(view, "#key-openai .key-saved", "3333") end)
    assert Accounts.api_key(user.id, "openai") == {:ok, "sk-current-key-3333"}
    refute render(view) =~ "sk-cancelled-key-2222"
    refute render(view) =~ "sk-current-key-3333"
    refute inspect(:sys.get_state(view.pid).socket.assigns) =~ "sk-current-key-3333"
  end

  test "closing the account page before validation finishes does not save a key", ctx do
    %{conn: conn, user: user} = ctx
    block_key_checks()
    {:ok, view, _} = live(conn, "/cuenta")

    view
    |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-abandoned-key-4444")
    |> render_submit()

    checker = pending_check()
    assert :ok == stop_supervised({Dragonex.Test.LiveViewFixture, view.pid})
    release_check(checker)
    assert Accounts.api_key(user.id, "openai") == :error
  end

  test "a pending check cannot restore a key removed in another account page", ctx do
    %{conn: conn, user: user} = ctx
    :ok = Accounts.put_api_key(user, "openai", "sk-original-key-1111")
    block_key_checks()
    {:ok, first, _} = live(conn, "/cuenta")
    {:ok, second, _} = live(conn, "/cuenta")

    first
    |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-pending-key-2222")
    |> render_submit()

    checker = pending_check()
    second |> element("#key-openai button", "Quitar") |> render_click()
    release_check(checker)
    eventually(fn -> has_element?(first, "#key-error-openai", "La clave cambió") end)
    assert Accounts.api_key(user.id, "openai") == :error
    refute has_element?(first, "#key-openai .key-saved")
    refute render(first) =~ "sk-pending-key-2222"
    refute has_element?(first, "#key-form-openai button[disabled]")
  end

  test "a pending check cannot replace a newer saved generation", ctx do
    %{conn: conn, user: user} = ctx
    :ok = Accounts.put_api_key(user, "openai", "sk-original-key-1111")
    block_key_checks()
    {:ok, view, _} = live(conn, "/cuenta")

    view
    |> form("#key-form-openai", provider: "openai", provider_api_key: "sk-pending-key-2222")
    |> render_submit()

    checker = pending_check()
    :ok = Accounts.put_api_key(user, "openai", "sk-newer-key-3333")
    release_check(checker)
    eventually(fn -> has_element?(view, "#key-error-openai", "La clave cambió") end)
    assert Accounts.api_key(user.id, "openai") == {:ok, "sk-newer-key-3333"}
    assert has_element?(view, "#key-openai .key-saved", "3333")
  end

  test "topbar places Partidas, Héroes, language switch, and user dropdown menu in order", %{
    conn: conn,
    user: user
  } do
    {:ok, _view, html} = live(conn, "/cuenta/perfil")

    pos_partidas = :binary.match(html, ">Partidas<") |> elem(0)
    pos_heroes = :binary.match(html, ">Héroes<") |> elem(0)
    pos_lang = :binary.match(html, ~s(class="lang-switch")) |> elem(0)
    pos_menu = :binary.match(html, ~s(id="user-menu")) |> elem(0)

    assert pos_partidas < pos_heroes
    assert pos_heroes < pos_lang
    assert pos_lang < pos_menu

    dom = LazyHTML.from_document(html)
    assert Enum.count(LazyHTML.query(dom, "#user-menu summary .user-name")) == 1

    assert LazyHTML.text(LazyHTML.query(dom, "#user-menu summary .user-name")) =~
             user.display_name

    assert Enum.count(LazyHTML.query(dom, "#user-menu a[href='/cuenta/perfil']")) == 1
    assert Enum.count(LazyHTML.query(dom, "#user-menu a[href='/cuenta/claves']")) == 1
    assert Enum.count(LazyHTML.query(dom, "#user-menu form#logout-form[action='/logout']")) == 1
  end

  test "profile page lets the player update display_name and syncs the topbar", %{
    conn: conn,
    user: user
  } do
    {:ok, view, _} = live(conn, "/cuenta/perfil")

    assert has_element?(view, "#profile-form")
    refute has_element?(view, "#key-form-openai")

    view
    |> form("#profile-form", display_name: "  Lyra Estrella  ")
    |> render_submit()

    assert has_element?(view, ".profile-ok", "Nombre actualizado")
    assert_push_event(view, "user_updated", %{display_name: "Lyra Estrella"})
    assert Accounts.get_user(user.id).display_name == "Lyra Estrella"

    view
    |> form("#profile-form", display_name: "   ")
    |> render_submit()

    assert has_element?(view, "#profile-error")
    assert Accounts.get_user(user.id).display_name == "Lyra Estrella"
  end

  test "profile page lets password users change password with current password check", %{
    conn: conn,
    user: user
  } do
    {:ok, view, _} = live(conn, "/cuenta/perfil")

    view
    |> form("#password-form-0",
      current_password: "wrong-password",
      password: "new-password-123",
      password_confirmation: "new-password-123"
    )
    |> render_submit()

    assert has_element?(view, "#password-error", "contraseña actual")

    view
    |> form("#password-form-0",
      current_password: "password123",
      password: "new-password-123",
      password_confirmation: "different-123"
    )
    |> render_submit()

    assert has_element?(view, "#password-error", "no coinciden")

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        view
        |> form("#password-form-0",
          current_password: "password123",
          password: "new-password-123",
          password_confirmation: "new-password-123"
        )
        |> render_submit()
      end)

    refute log =~ "new-password-123"
    assert has_element?(view, ".profile-ok", "Contraseña actualizada")
    assert {:ok, _} = Accounts.authenticate(user.email, "new-password-123")
    assert {:error, :invalid} = Accounts.authenticate(user.email, "password123")
  end

  test "switching between profile and keys tabs works seamlessly", %{conn: conn} do
    {:ok, view, _} = live(conn, "/cuenta/perfil")
    assert has_element?(view, "#profile-form")

    view |> element(".account-tabs a[href='/cuenta/claves']") |> render_click()
    assert has_element?(view, "#key-form-openai")
    refute has_element?(view, "#profile-form")
  end

  defp block_key_checks do
    test_pid = self()

    Application.put_env(:dragonex, :ai_http,
      plug: fn conn ->
        send(test_pid, {:key_check_started, self()})

        receive do
          :finish -> Req.Test.json(conn, %{"data" => [%{"id" => "gpt-test"}]})
        end
      end
    )
  end

  defp pending_check do
    assert_receive {:key_check_started, pid}
    on_exit(fn -> send(pid, :finish) end)
    pid
  end

  defp release_check(pid) do
    ref = Process.monitor(pid)
    send(pid, :finish)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
  end

  defp stub(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bearer sk-good-key-abcd"] -> Req.Test.json(conn, %{"data" => [%{"id" => "gpt-5-mini"}]})
      _ -> Plug.Conn.send_resp(conn, 401, "")
    end
  end

  defp eventually(fun, attempts \\ 100) do
    cond do
      fun.() -> :ok
      attempts == 0 -> flunk("condition never held")
      true -> Process.sleep(10) && eventually(fun, attempts - 1)
    end
  end
end
