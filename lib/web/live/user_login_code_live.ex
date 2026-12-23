defmodule Web.UserLoginCodeLive do
  use Web, :live_view_narrow_layout

  alias App.Adapter.Twilio

  # Shown after asking for a code. The email or number comes from the session, so a
  # refresh keeps this page; sign-up links here with the email in the query instead. Like
  # the login form, the submit goes through LiveView, then posts to the controller, which
  # logs in. The button stays busy until that POST leaves the page.
  def mount(params, session, socket) do
    socket =
      assign(socket, take_attendance?: Web.TakeAttendanceLive.path?(session["user_return_to"]))

    case {session["login_phone"], session["login_email"] || params["email"]} do
      {nil, nil} ->
        {:ok, push_navigate(socket, to: ~p"/login")}

      {nil, email} ->
        {:ok, assign_form(socket, "email", email, session)}

      {phone, _email} ->
        {:ok, assign_form(socket, "phone", phone, session)}
    end
  end

  # Remember me is off until ticked, and stays ticked after a wrong or a new code.
  defp assign_form(socket, field, value, session) do
    remember_me = to_string(session["login_remember_me"] == true)
    form = to_form(%{field => value, "code" => nil, "remember_me" => remember_me}, as: "user")

    assign(socket,
      page_title: "Enter your code",
      field: field,
      value: value,
      form: form,
      remember_me: remember_me,
      trigger_submit: false
    )
  end

  def render(assigns) do
    ~H"""
    <div id="login-code">
      <h1 class="heading">Enter your code</h1>
      <p :if={@take_attendance?} id="login-take-attendance" class="lead">
        Log in to take attendance.
      </p>
      <p :if={@field == "email"}>
        If <strong>{@value}</strong> can use SAR Duty, we've emailed it an 8-digit code. It
        works once, for 15 minutes.
      </p>
      <p :if={@field == "phone"}>
        If <strong>{Service.Phone.format(@value)}</strong> can use SAR Duty, we've texted it an
        8-digit code. It works once, for 15 minutes.
      </p>
      <.form
        for={@form}
        id="login_code_form"
        action={~p"/login"}
        phx-submit="submit"
        phx-trigger-action={@trigger_submit}
      >
        <input type="hidden" name={@form[@field].name} value={@value} />
        <.input
          field={@form[:code]}
          type="text"
          label="Code"
          required
          autocomplete="one-time-code"
          inputmode="numeric"
          maxlength="12"
        />
        <div :if={@field == "phone"} id="login-webotp" phx-hook="WebOTP" />
        <.input
          field={@form[:remember_me]}
          type="checkbox"
          phx-change="remember"
          label="Remember me on this computer for 60 days"
        >
          <span :if={@take_attendance?} id="remember-shared-device">
            On a device the team shares, leave this unticked. Log out when you're done.
          </span>
          <span :if={!@take_attendance?}>
            Leave it off on a shared computer. Then closing the browser logs you out.
          </span>
        </.input>
        <.form_actions>
          <.button
            id="login_code_submit"
            variant={:success}
            disabled={@trigger_submit}
            phx-disable-with="Logging in…"
          >
            {if @trigger_submit, do: "Logging in…", else: "Log in"}
          </.button>
        </.form_actions>
      </.form>
      <%= if @field == "email" do %>
        <p class="text-text-muted">
          No email after a few minutes? Check your spam folder, or ask a team admin to check
          your access. Codes go only to people whose team lets them log in.
        </p>
        <.new_code_form value={@value} remember_me={@remember_me} />
        <p class="action">
          <.a id="login-again" navigate={~p"/login"}>Use a different email</.a>
        </p>
      <% else %>
        <p class="text-text-muted">
          No text after a few minutes? Ask a team admin to check your access. Codes go only to
          people whose team lets them log in. Two people with the same number get a code by
          email instead.
        </p>
        <.new_code_form value={@value} remember_me={@remember_me} />
        <p :if={not Twilio.delivers?()} id="login-dev-text">
          In development the text is kept in the <.a href="/dev/outbox" external={true}>outbox</.a>, not sent.
        </p>
        <p class="action">
          <.a id="login-again" navigate={~p"/login"}>Use a different number or an email</.a>
        </p>
      <% end %>
    </div>
    """
  end

  attr :value, :string, required: true
  attr :remember_me, :string, required: true

  defp new_code_form(assigns) do
    ~H"""
    <.form for={%{}} as={:user} id="new_code_form" action={~p"/login/code"} class="mb-4">
      <input type="hidden" name="user[login]" value={@value} />
      <input type="hidden" name="user[remember_me]" value={@remember_me} />
      <input type="hidden" name="user[new_code]" value="true" />
      <.button id="new_code_submit">Send a new code</.button>
    </.form>
    """
  end

  def handle_event("submit", %{"user" => params}, socket) do
    {:noreply, assign(socket, form: to_form(params, as: "user"), trigger_submit: true)}
  end

  # Only the box, never the code, so typing or autofill of a code isn't touched.
  def handle_event("remember", %{"user" => %{"remember_me" => remember_me}}, socket),
    do: {:noreply, assign(socket, remember_me: remember_me)}
end
