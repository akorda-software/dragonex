defmodule DragonexWeb.UserSessionController do
  @moduledoc """
  Classic controller-based auth (login / register / logout).

  Uses session cookies. Login opens the lobby. A valid registration request
  always leads to sign-in, including a duplicate address.
  """

  use DragonexWeb, :controller
  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.Accounts
  alias DragonexWeb.UserAuth

  plug(:require_password_accounts when action in [:register_form, :register, :login])
  plug(DragonexWeb.RequestLimits, :register when action in [:register])
  plug(DragonexWeb.RequestLimits, :login when action in [:login])

  def login_form(conn, _params) do
    if conn.assigns[:current_user] do
      redirect(conn, to: "/")
    else
      render(conn, :login, email: "")
    end
  end

  def login(conn, %{"email" => email, "password" => password})
      when is_binary(email) and is_binary(password) do
    case Accounts.authenticate(email, password) do
      {:ok, user} ->
        conn
        |> UserAuth.log_in(user, :password)
        |> put_flash(
          :info,
          dgettext("ui", "¡Bienvenido de nuevo, %{name}!", name: user.display_name)
        )
        |> redirect(to: "/")

      {:error, :invalid} ->
        conn
        |> put_flash(:error, dgettext("ui", "Email o contraseña incorrectos."))
        |> render(:login, email: email)
    end
  end

  def login(conn, _), do: send_resp(conn, 400, "Invalid form")

  def register_form(conn, _params) do
    if conn.assigns[:current_user] do
      redirect(conn, to: "/")
    else
      render(conn, :register, values: %{}, errors: %{})
    end
  end

  def register(conn, %{"email" => email, "password" => password, "display_name" => name} = params)
      when is_binary(email) and is_binary(name) and is_binary(password) do
    attrs = %{
      email: email,
      password: password,
      # The form always repeats the password; a missing field never matches.
      password_confirmation: params["password_confirmation"] || "",
      display_name: name
    }

    case Accounts.register(attrs) do
      {:ok, _user} ->
        registration_received(conn)

      {:error, %{errors: [email: {_message, [constraint: :unique, constraint_name: _]}]}} ->
        registration_received(conn)

      {:error, :password_accounts_disabled} ->
        google_only(conn)

      {:error, changeset} ->
        conn
        |> put_flash(:error, dgettext("ui", "Revisa los campos marcados."))
        |> render(:register,
          values: %{"display_name" => name, "email" => email},
          errors: field_errors(changeset)
        )
    end
  end

  def register(conn, _), do: send_resp(conn, 400, "Invalid form")

  defp require_password_accounts(conn, _opts) do
    if Accounts.password_accounts?(), do: conn, else: conn |> google_only() |> halt()
  end

  defp google_only(conn) do
    conn
    |> put_flash(:info, dgettext("ui", "Usa Google para entrar en tu cuenta."))
    |> redirect(to: "/login")
  end

  defp registration_received(conn) do
    conn
    |> put_flash(:info, dgettext("ui", "Continúa en Entrar con tu correo y contraseña."))
    |> redirect(to: "/login")
  end

  def logout(conn, _params) do
    conn
    |> UserAuth.log_out()
    |> put_flash(:info, dgettext("ui", "Sesión cerrada."))
    |> redirect(to: "/login")
  end

  # One message per form field, the first check it failed (Ecto prepends, so
  # the last pair wins). The confirmation's error belongs to its own field.
  defp field_errors(changeset) do
    changeset.errors
    |> Map.new(fn {field, error} ->
      {to_string(field), DragonexWeb.ErrorTranslation.translate_error(error)}
    end)
  end
end
