defmodule Web.PhotoAskLive do
  use Web, :live_view_app_layout

  import Web.Components.EmailPreview
  import Web.Components.Table, only: [table: 1]

  alias App.Mailer.PhotoAskMailer
  alias App.Model.Member
  alias App.Model.Standing
  alias App.Model.Team
  alias App.Operation.AskForPhoto
  alias App.Operation.CleanUpPhoto
  alias App.Validate.Message
  alias Service.Format
  alias Web.PhotoCollectionLive

  # Ask for a photo, /teams/:subdomain/photos/members/ask (#1030), the Email members
  # pattern (/styles/email-members): check who, read the email, confirm. The table lists
  # every member with no photo, a check box each and when each was last asked. Anyone
  # asked in the last 7 days starts unchecked, and a line under the table says who;
  # checking them anyway makes the confirm say so and wait on Making an exception
  # (/styles/confirm-dialog#exception). `?member=<id>` asks that member, checked, for a
  # first photo, a new one, or again. AskForPhoto.plan/5 lists the rows, and call/6 makes
  # them again on send, asking only the checked ones it can.
  @exception "I know members asked in the last 7 days should not be asked again. I'm making an exception."

  def mount(params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.photos?(team), do: raise(Web.Status.NotFound)

    member = if id = params["member"], do: Member.find!(team, id)

    socket
    |> assign(page_title: title(member), member: member, back: back(team, member))
    |> assign_rows(DateTime.utc_now())
    |> assign_message("")
    |> then(&{:ok, &1})
  end

  # The plan's rows, checked where it starts them, and who asks.
  defp assign_rows(socket, now) do
    %{current_team: team, current_user: user, member: member} = socket.assigns
    rows = AskForPhoto.load_plan(team, member || :everyone, now)

    assign(socket,
      rows: rows,
      now: now,
      checked: MapSet.new(for row <- rows, row.checked?, do: row.member.id),
      standings: Standing.by_member(team, Enum.map(rows, & &1.member), now),
      asker: %{name: Member.name_for_user(team, user, now), email: user.email},
      clean_up?: CleanUpPhoto.available?()
    )
  end

  defp title(nil), do: "Ask for photos"
  defp title(_member), do: "Ask for a photo"

  @doc "The page that asks `member`, or everyone with no photo when nil."
  def path(team, nil), do: ~p"/teams/#{team}/photos/members/ask"
  def path(team, member), do: ~p"/teams/#{team}/photos/members/ask?#{[member: member.id]}"

  # Where Cancel goes, and sending lands: the member's ID Card tab, or Photos.
  defp back(team, nil), do: PhotoCollectionLive.view_path(team, :members)
  defp back(team, member), do: ~p"/teams/#{team}/members/#{member.id}/card"

  # The message as typed, and the email with it, for the first member checked.
  defp assign_message(socket, message) do
    %{current_team: team, asker: asker, clean_up?: clean_up?} = socket.assigns
    member = preview_member(socket.assigns)

    preview =
      member &&
        PhotoAskMailer.preview(member, team, asker, Message.normalize(message), clean_up?)

    assign(socket, form: to_form(%{"message" => message}), preview: preview)
  end

  defp preview_member(%{rows: rows, checked: checked}) do
    row =
      Enum.find(rows, &MapSet.member?(checked, &1.member.id)) ||
        Enum.find(rows, &is_nil(&1.reason))

    row && row.member
  end

  # The checks as the page sends them, kept to the rows that can be asked.
  def handle_event("change", params, socket) do
    checked = params |> member_ids() |> MapSet.new()

    askable =
      for row <- socket.assigns.rows, is_nil(row.reason), into: MapSet.new(), do: row.member.id

    {:noreply,
     socket
     |> assign(checked: MapSet.intersection(checked, askable))
     |> assign_message(params["message"] || "")}
  end

  # Who is asked is the plan as it stands now, checked on the page.
  def handle_event("send", params, socket) do
    %{current_team: team, current_user: user, member: member} = socket.assigns
    message = params["message"] || ""
    scope = member || :everyone

    case AskForPhoto.call(team, user, scope, member_ids(params), message, DateTime.utc_now()) do
      {:ok, asks} ->
        {:noreply, sent(socket, asks)}

      {:error, reason} ->
        {:noreply,
         socket |> assign_message(message) |> put_flash(:error, AskForPhoto.error_text(reason))}
    end
  end

  defp member_ids(params),
    do: for(id <- params["member_ids"] || [], {id, ""} <- [Integer.parse(id)], do: id)

  defp sent(socket, []),
    do:
      socket |> put_flash(:error, "Nobody was emailed.") |> push_navigate(to: socket.assigns.back)

  defp sent(socket, asks) do
    text = asks |> length() |> Format.count(one: "%d member asked.", many: "%d members asked.")
    socket |> put_flash(:info, text) |> push_navigate(to: socket.assigns.back)
  end

  # The rows checked, those asked lately among them, and those asked lately left out.
  defp assign_checks(%{rows: rows, checked: checked} = assigns) do
    {checked_rows, unchecked_rows} = Enum.split_with(rows, &MapSet.member?(checked, &1.member.id))

    assign(assigns,
      count: length(checked_rows),
      again: Enum.filter(checked_rows, & &1.recent?),
      left: Enum.filter(unchecked_rows, &(&1.recent? and is_nil(&1.reason)))
    )
  end

  def render(assigns) do
    assigns = assign_checks(assigns)

    ~H"""
    <.breadcrumbs>
      <:item label="Photos" path={PhotoCollectionLive.view_path(@current_team, :members)} />
      <:item label={@page_title} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p id="ask-lead" class="lead measure">
      {@current_team.name} emails each member a link to add a photo. It needs no login.
    </p>

    <.form for={@form} id="ask-form" phx-change="change" phx-submit="send">
      <section id="ask-who">
        <h2 class="subheading">{if @member, do: "Member", else: "Members without a photo"}</h2>
        <p :if={@rows == []} id="ask-nobody">Every member has a photo.</p>
        <.table
          :if={@rows != []}
          id="ask-to"
          rows={@rows}
          row_id={&"ask-to-#{&1.member.id}"}
          class="table-striped w-fit"
        >
          <:col :let={row} label="" class="w-px" select_all>
            <input
              :if={!row.reason}
              type="checkbox"
              id={"ask-select-#{row.member.id}"}
              name="member_ids[]"
              value={row.member.id}
              checked={MapSet.member?(@checked, row.member.id)}
            />
          </:col>
          <:col :let={row} label="Member">
            <.member_cell
              member={row.member}
              team={@current_team}
              standing={@standings[row.member.id]}
              label_for={!row.reason && "ask-select-#{row.member.id}"}
            />
            <div :if={row.reason} id={"ask-to-#{row.member.id}-why"} class="hint">
              {reason_text(row.reason)}
            </div>
          </:col>
          <:col :let={row} label="Asked">
            <span :if={row.ask} class="whitespace-nowrap">
              <.date_cell value={row.ask.asked_at} timezone={@current_team.timezone} />
              <.badge :if={row.recent?} kind={:primary}>
                {Format.time_ago(row.ask.asked_at, @now, @current_team.timezone)}
              </.badge>
            </span>
          </:col>
          <:col :let={row} label="Email">{row.member.email}</:col>
        </.table>
        <p :if={@left != []} id="ask-recent" class="hint mt-2">
          {left_text(@left, @now, @current_team.timezone)}
        </p>
      </section>

      <section :if={@preview} id="ask-preview-section" class="mt-8">
        <div class="measure">
          <.input
            field={@form[:message]}
            id="ask-message"
            type="textarea"
            label="Message (optional)"
            rows="4"
            maxlength={Message.max_length()}
            phx-debounce="300"
          >
            Your own words, in the email. Up to {Message.limit_text()}.
          </.input>
        </div>
        <h2 class="subheading">What they get</h2>
        <p class="hint mb-3">
          From {@current_team.name}. Replies come to you at {@asker.email}.
        </p>
        <.email_preview subject={@preview.subject} html={@preview.html} />
      </section>

      <.form_actions class="mt-8">
        <.button
          :if={@preview}
          id="ask-send"
          variant={:primary}
          disabled={@count == 0}
          phx-disable-with="Sending…"
          {send_confirm(
            @count,
            "Email #{members_text(@count)} to ask for a photo?",
            ["Each gets a link to add a photo, with no login."],
            again(@again, @now, @current_team.timezone)
          )}
        >
          {Format.count(@count, one: "Ask %d member", many: "Ask %d members")}
        </.button>
        <.button id="ask-cancel" navigate={@back}>Cancel</.button>
      </.form_actions>
    </.form>
    """
  end

  defp members_text(count), do: Format.count(count, one: "%d member", many: "%d members")

  defp reason_text(:no_email), do: "No email, so cannot be asked"
  defp reason_text(:retiring), do: "Retiring, so is not asked"
  defp reason_text(:not_a_person), do: "Not a person, so is not asked"

  # Members asked lately and not checked, under the table: named up to 3, then counted.
  defp left_text([row], now, timezone),
    do: "#{row.member.name} was asked #{asked_when(row, now, timezone)}, so is not checked."

  defp left_text(rows, _now, _timezone) do
    who = names_or_count(Enum.map(rows, & &1.member.name), members_text(length(rows)))
    "#{who} were asked in the last #{Format.days(AskForPhoto.recent_days())}, so are not checked."
  end

  # Members asked lately and checked anyway: the confirm's warning line, and its box.
  defp again([], _now, _timezone), do: nil
  defp again(rows, now, timezone), do: {again_text(rows, now, timezone), @exception}

  defp again_text([row], now, timezone),
    do: "#{row.member.name} was asked #{asked_when(row, now, timezone)}."

  defp again_text(rows, _now, _timezone) do
    days = Format.days(AskForPhoto.recent_days())

    if name_them?(rows) do
      "#{rows |> Enum.map(& &1.member.name) |> Format.and_list()} were asked in the last #{days}."
    else
      "#{length(rows)} of them were asked in the last #{days}."
    end
  end

  # "2 days ago", "yesterday", "3 hours ago".
  defp asked_when(row, now, timezone) do
    {first, rest} = row.ask.asked_at |> Format.time_ago(now, timezone) |> String.split_at(1)
    String.downcase(first) <> rest
  end
end
