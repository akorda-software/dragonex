defmodule DragonexWeb.AccountLive do
  @moduledoc """
  Tu cuenta: player profile (`/cuenta/perfil`) and own AI provider keys
  (`/cuenta` and `/cuenta/claves`).

  A key is checked against its provider (listing models is free) before it is
  saved, sealed, by `Dragonex.Accounts.put_api_key/3`. The plaintext travels
  only from the form to that check and save: it never lands in the socket
  assigns and is never rendered back — only its last characters are.
  """

  use DragonexWeb, :live_view
  use Gettext, backend: Dragonex.Gettext

  alias Dragonex.{Accounts, AIProviders}
  alias Dragonex.Accounts.KeyVault

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    {:ok,
     assign(socket,
       keys: keys(user),
       checking: nil,
       checking_ref: nil,
       checking_version: nil,
       errors: %{},
       saved: nil,
       display_name_input: user.display_name,
       profile_error: nil,
       profile_saved: false,
       password_error: nil,
       password_saved: false,
       password_form_key: 0
     )}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, assign(socket, section: section(socket.assigns.live_action))}
  end

  defp section(:profile), do: :profile
  defp section(_), do: :keys

  @impl true
  def handle_event("save_profile", %{"display_name" => name}, socket) do
    case Accounts.update_profile(socket.assigns.current_user, %{display_name: name}) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(
           current_user: updated,
           display_name_input: updated.display_name,
           profile_error: nil,
           profile_saved: true
         )
         |> push_event("user_updated", %{display_name: updated.display_name})}

      {:error, changeset} ->
        {:noreply,
         assign(socket,
           display_name_input: if(is_binary(name), do: name, else: ""),
           profile_error: first_error(changeset, :display_name),
           profile_saved: false
         )}
    end
  end

  def handle_event("save_profile", _, socket), do: {:noreply, socket}

  def handle_event("change_password", params, socket) do
    case Accounts.change_password(socket.assigns.current_user, params) do
      {:ok, updated} ->
        {:noreply,
         assign(socket,
           current_user: updated,
           password_error: nil,
           password_saved: true,
           password_form_key: socket.assigns.password_form_key + 1
         )}

      {:error, :invalid_current_password} ->
        {:noreply,
         assign(socket,
           password_error: dgettext("ui", "La contraseña actual no es correcta."),
           password_saved: false
         )}

      {:error, :password_accounts_disabled} ->
        {:noreply, assign(socket, password_saved: false)}

      {:error, changeset} ->
        error =
          first_error(changeset, :password_confirmation) ||
            first_error(changeset, :password) ||
            dgettext("ui", "No se pudo cambiar la contraseña.")

        {:noreply, assign(socket, password_error: error, password_saved: false)}
    end
  end

  def handle_event("save_key", %{"provider" => provider, "provider_api_key" => key}, socket) do
    key = if is_binary(key) and byte_size(key) <= 1024, do: String.trim(key)

    cond do
      is_nil(AIProviders.get(provider)) or not is_nil(socket.assigns.checking) ->
        {:noreply, socket}

      not Accounts.valid_api_key?(key) ->
        error = if key == "", do: :blank, else: :invalid

        {:noreply,
         assign(socket,
           saved: nil,
           errors: Map.put(socket.assigns.errors, provider, key_error({:error, error}))
         )}

      true ->
        parent = self()
        user_id = socket.assigns.current_user.id
        version = Accounts.api_key_version(user_id, provider)
        ref = make_ref()

        Task.Supervisor.start_child(ExAgent.TaskSupervisor, fn ->
          result =
            with {:ok, _models} <- AIProviders.list_models(provider, key) do
              {:ok, KeyVault.seal(key, user_id, provider)}
            end

          send(parent, {:key_checked, ref, provider, result})
        end)

        {:noreply,
         assign(socket,
           checking: provider,
           checking_ref: ref,
           checking_version: version,
           saved: nil,
           errors: Map.delete(socket.assigns.errors, provider)
         )}
    end
  end

  def handle_event("save_key", _, socket), do: {:noreply, socket}

  def handle_event("delete_key", %{"provider" => provider}, socket) do
    # A pending replacement must not re-create a key after the player removes
    # it. The task only checks the provider; this process owns the write.
    socket =
      if socket.assigns.checking == provider,
        do: assign(socket, checking: nil, checking_ref: nil, checking_version: nil),
        else: socket

    result =
      if AIProviders.get(provider),
        do: Accounts.delete_api_key(socket.assigns.current_user, provider),
        else: :ok

    errors =
      case result do
        :ok -> Map.delete(socket.assigns.errors, provider)
        error -> Map.put(socket.assigns.errors, provider, key_error(error))
      end

    {:noreply,
     assign(socket, keys: keys(socket.assigns.current_user), saved: nil, errors: errors)}
  end

  @impl true
  def handle_info(
        {:key_checked, ref, provider, result},
        %{assigns: %{checking: provider, checking_ref: ref}} = socket
      ) do
    # Carry ciphertext through the mailbox so even a failed callback's "last
    # message" cannot reveal the key. It is opened only for the accepted write,
    # never assigned or rendered. Cancelled checks do not touch storage.
    result =
      case result do
        {:ok, sealed} ->
          with {:ok, key} <- KeyVault.open(sealed, socket.assigns.current_user.id, provider) do
            Accounts.put_api_key(socket.assigns.current_user, provider, key,
              expected_version: socket.assigns.checking_version
            )
          else
            :error -> {:error, :invalid}
          end

        error ->
          error
      end

    socket = assign(socket, checking: nil, checking_ref: nil, checking_version: nil)

    case result do
      :ok ->
        {:noreply, assign(socket, keys: keys(socket.assigns.current_user), saved: provider)}

      error ->
        {:noreply,
         assign(socket,
           keys: keys(socket.assigns.current_user),
           errors: Map.put(socket.assigns.errors, provider, key_error(error))
         )}
    end
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  defp keys(user), do: Map.new(Accounts.list_api_keys(user), &{&1.provider, &1})

  defp key_error({:error, :blank}), do: dgettext("ui", "Pega la clave antes de guardarla.")

  defp key_error({:error, :invalid}),
    do: dgettext("ui", "Eso no parece una clave: sin espacios, entre 8 y 512 caracteres.")

  defp key_error({:error, :tables_not_updated}),
    do:
      dgettext(
        "ui",
        "La clave se ha actualizado, pero alguna mesa no pudo cambiar de modelo. Recarga la mesa antes de reanudar."
      )

  defp key_error({:error, :stale_key}),
    do:
      dgettext(
        "ui",
        "La clave cambió mientras se comprobaba. Vuelve a guardarla si quieres sustituir la clave actual."
      )

  defp key_error(error), do: AIProviders.error_message(error)

  defp first_error(%Ecto.Changeset{errors: errors}, field) do
    case Keyword.get(errors, field) do
      {msg, opts} ->
        Enum.reduce(opts, msg, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)

      nil ->
        nil
    end
  end

  defp auth_method_label(user) do
    cond do
      is_binary(user.google_sub) and is_binary(user.password_hash) ->
        dgettext("ui", "Google y contraseña")

      is_binary(user.google_sub) ->
        dgettext("ui", "Google")

      true ->
        dgettext("ui", "Correo y contraseña")
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        providers: AIProviders.all(),
        section: assigns[:section] || section(assigns.live_action)
      )

    ~H"""
    <div class="page page-narrow account">
      <.link navigate="/" class="nav-link">{dgettext("ui", "← partidas")}</.link>

      <header class="page-head">
        <div>
          <h1 class="page-title">{dgettext("ui", "Tu cuenta")}</h1>
          <p class="sub">{@current_user.display_name} · {@current_user.email}</p>
        </div>
        <%!-- On phones or direct visits, logging out is also available here. --%>
        <form action="/logout" method="post" class="account-logout">
          <input type="hidden" name="_method" value="delete" />
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <button type="submit" class="btn btn-sm btn-ghost">{dgettext("ui", "cerrar sesión")}</button>
        </form>
      </header>

      <nav class="tabs account-tabs" aria-label={dgettext("ui", "Secciones de cuenta")}>
        <.link patch="/cuenta/perfil" class={"tab#{if @section == :profile, do: " active"}"} aria-current={if @section == :profile, do: "page"}>
          <i class="px px-shield" aria-hidden="true"></i>
          <span>{dgettext("ui", "Mi perfil")}</span>
        </.link>
        <.link patch="/cuenta/claves" class={"tab#{if @section == :keys, do: " active"}"} aria-current={if @section == :keys, do: "page"}>
          <i class="px px-key" aria-hidden="true"></i>
          <span>{dgettext("ui", "Claves API")}</span>
        </.link>
      </nav>

      <%= if @section == :profile do %>
        <section class="panel" aria-labelledby="profile-title">
          <h2 id="profile-title">{dgettext("ui", "Mi perfil")}</h2>

          <div class="profile-meta">
            <div class="profile-meta-item">
              <span class="profile-meta-label">{dgettext("ui", "Correo electrónico")}</span>
              <span class="profile-meta-value">{@current_user.email}</span>
            </div>
            <div class="profile-meta-item">
              <span class="profile-meta-label">{dgettext("ui", "Acceso")}</span>
              <span class="profile-meta-value">{auth_method_label(@current_user)}</span>
            </div>
          </div>

          <form id="profile-form" class="profile-form" phx-submit="save_profile">
            <div class="field">
              <label for="profile-display-name">{dgettext("ui", "Nombre visible")}</label>
              <input
                id="profile-display-name"
                type="text"
                name="display_name"
                value={@display_name_input}
                maxlength="60"
                required
                aria-invalid={to_string(@profile_error != nil)}
                aria-describedby={if @profile_error, do: "profile-error"}
              />
              <p :if={@profile_error} id="profile-error" class="field-error" role="alert">{@profile_error}</p>
            </div>
            <div class="profile-actions">
              <button type="submit" class="btn btn-sm btn-primary">{dgettext("ui", "Guardar nombre")}</button>
              <p :if={@profile_saved} class="profile-ok" role="status">{dgettext("ui", "Nombre actualizado.")}</p>
            </div>
          </form>
        </section>

        <section :if={Accounts.password_accounts?() && is_binary(@current_user.password_hash)} class="panel" aria-labelledby="password-title">
          <h2 id="password-title">{dgettext("ui", "Contraseña")}</h2>
          <p class="account-intro">
            {dgettext("ui", "Cambia la contraseña de acceso a tu cuenta. Debe tener al menos 8 caracteres.")}
          </p>

          <form id={"password-form-#{@password_form_key}"} class="profile-form" phx-submit="change_password" autocomplete="off">
            <div class="field">
              <label for="current-password">{dgettext("ui", "Contraseña actual")}</label>
              <input id="current-password" type="password" name="current_password" autocomplete="current-password" required />
            </div>
            <div class="field">
              <label for="new-password">{dgettext("ui", "Nueva contraseña")}</label>
              <input id="new-password" type="password" name="password" autocomplete="new-password" minlength="8" required />
            </div>
            <div class="field">
              <label for="confirm-password">{dgettext("ui", "Repite la nueva contraseña")}</label>
              <input id="confirm-password" type="password" name="password_confirmation" autocomplete="new-password" minlength="8" required />
            </div>
            <p :if={@password_error} id="password-error" class="error" role="alert">{@password_error}</p>
            <div class="profile-actions">
              <button type="submit" class="btn btn-sm btn-primary">{dgettext("ui", "Cambiar contraseña")}</button>
              <p :if={@password_saved} class="profile-ok" role="status">{dgettext("ui", "Contraseña actualizada.")}</p>
            </div>
          </form>
        </section>

        <section :if={Accounts.password_accounts?() && Dragonex.Accounts.Google.configured?() && is_nil(@current_user.google_sub)} class="panel" aria-labelledby="google-link-title">
          <h2 id="google-link-title">{dgettext("ui", "Vincular Google")}</h2>
          <form action="/auth/google/link" method="post" class="profile-form">
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <div class="field">
              <label for="google-link-password">{dgettext("ui", "Confirma tu contraseña para vincular Google")}</label>
              <input id="google-link-password" type="password" name="password" autocomplete="current-password" required />
            </div>
            <div class="profile-actions">
              <button type="submit" class="btn btn-sm btn-primary">{dgettext("ui", "Vincular Google")}</button>
            </div>
          </form>
        </section>
      <% else %>
        <section class="panel" aria-labelledby="keys-title">
          <h2 id="keys-title">{dgettext("ui", "Claves de IA")}</h2>
          <p class="account-intro">
            {dgettext("ui", "Sin claves, tus mesas usan el modelo de la casa. Con una clave tuya puedes elegir cualquier modelo de ese proveedor en los Ajustes de IA de tus partidas; lo pagas tú, directamente al proveedor.")}
          </p>
          <p class="account-intro">
            {dgettext("ui", "Guardamos las claves cifradas y nunca te las volvemos a mostrar: solo sus últimos caracteres.")}
          </p>

          <div class="key-list">
            <div :for={p <- @providers} id={"key-#{p.id}"} class="key-row">
              <div class="key-head">
                <strong>{p.name}</strong>
                <span :if={@keys[p.id]} class="badge key-saved">{dgettext("ui", "Guardada · …%{hint}", hint: @keys[p.id].hint)}</span>
                <a href={p.keys_url} target="_blank" rel="noopener noreferrer" class="key-get">{dgettext("ui", "Conseguir una clave")}</a>
              </div>

              <form id={"key-form-#{p.id}"} class="key-form" phx-submit="save_key" autocomplete="off">
                <input type="hidden" name="provider" value={p.id} />
                <input
                  type="password"
                  name="provider_api_key"
                  autocomplete="off"
                  spellcheck="false"
                  placeholder={if @keys[p.id], do: dgettext("ui", "Pega otra clave para sustituirla"), else: dgettext("ui", "Pega tu clave")}
                  aria-label={dgettext("ui", "Clave de %{provider}", provider: p.name)}
                  aria-describedby={if @errors[p.id], do: "key-error-#{p.id}"}
                  disabled={@checking != nil}
                />
                <button type="submit" class="btn btn-sm btn-primary" disabled={@checking != nil}>
                  {if @checking == p.id, do: dgettext("ui", "Comprobando…"), else: dgettext("ui", "Guardar")}
                </button>
                <button
                  :if={@keys[p.id]}
                  type="button"
                  class="btn btn-sm btn-danger"
                  phx-click="delete_key"
                  phx-value-provider={p.id}
                  data-confirm={dgettext("ui", "¿Quitar tu clave de %{provider}? Las mesas que la usan volverán al modelo de la casa.", provider: p.name)}
                >
                  {dgettext("ui", "Quitar")}
                </button>
              </form>
              <p :if={@errors[p.id]} id={"key-error-#{p.id}"} class="error" role="alert">{@errors[p.id]}</p>
              <p :if={@saved == p.id} class="key-ok" role="status">{dgettext("ui", "Clave comprobada y guardada.")}</p>
            </div>
          </div>
        </section>
      <% end %>
    </div>
    """
  end
end
