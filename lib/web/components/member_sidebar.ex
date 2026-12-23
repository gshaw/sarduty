defmodule Web.Components.MemberSidebar do
  use Web, :function_component

  import Web.Components.A
  import Web.Components.Breadcrumbs
  import Web.Components.CopyButton
  import Web.Components.Email
  import Web.Components.OpenInMaps
  import Web.Components.PersonHead
  import Web.Components.Phone
  import Web.Components.Private

  alias App.Adapter.D4H
  alias App.Model.CustomField
  alias App.Model.EquipmentItem
  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.MembershipLetter
  alias App.Model.Milestone
  alias App.Model.Standing
  alias App.Model.Team
  alias Service.Format
  alias Web.Components.MilestoneList
  alias Web.Components.OpenInMaps

  @doc """
  Assigns the header's `last_attended_at` and `standing`, as the viewer sees it, the
  sidebar's `milestones`, the `equipment` that decides whether the tabs show Equipment,
  and for a team admin the member fields the team copies (#681), and `fields?`, whether
  the team copies any, which decides whether they show Fields (#705), and whether a
  photo of theirs waits for a check (#1029), for the socket's `member`. Call it when the member loads, not on every render: a form's change
  events re-render.
  """
  def load_sidebar(socket) do
    %{member: member, team_admin?: team_admin?} = socket.assigns
    standing = Standing.today(member, member.team)

    Phoenix.Component.assign(socket,
      last_attended_at: Member.last_attended_at(member),
      standing: Standing.visible(standing, team_admin?),
      milestones: Milestone.for_member(member, DateTime.utc_now()),
      equipment: EquipmentItem.held_by(member.team, member),
      field_rows: field_rows(member, team_admin?),
      fields?: fields?(member, team_admin?),
      log_chore?: log_chore?(socket.assigns, member),
      photo_waiting?: photo_waiting?(member, team_admin?)
    )
  end

  @doc """
  Whether a team admin who is on the team can log a chore for the member, from the
  Chores tab and the sidebar: a current member, not retiring and a person, on a team
  with chores on. A team admin from Adminland isn't on it, so has no member to log as.
  """
  def log_chore?(%{team_admin?: true, current_member: %Member{}}, member) do
    Team.chores?(member.team) and Member.current?(member, DateTime.utc_now()) and
      Member.counted?(member, Standing.retiring_ids(member.team))
  end

  def log_chore?(_assigns, _member), do: false

  @doc """
  Whether the ID card tab counts a photo: one the member added waits for a team admin
  to check (#1029), on a team with Member photos on.
  """
  def photo_waiting?(_member, false), do: false

  def photo_waiting?(member, true) do
    Team.member_photos?(member.team) and
      MemberPhoto.waiting?(member.team, member, DateTime.utc_now())
  end

  @doc """
  Whether the Fields tab shows: to a team admin when the team has member fields, so
  they can fill one in with Change fields (#705).
  """
  def fields?(_member, false), do: false

  def fields?(member, true),
    do: CustomField.member_fields(member.team_id, :team_admin) != []

  @doc "The member fields the Fields tab shows: team admins' alone, every one (#1056)."
  def field_rows(_member, false), do: []

  def field_rows(member, true) do
    member.team_id
    |> CustomField.member_fields(:team_admin)
    |> CustomField.rows(member.custom_values, member.team.timezone)
  end

  attr :member, :map, required: true
  attr :last_attended_at, :any, required: true, doc: "from load_sidebar/1"
  attr :standing, :any, required: true, doc: "from load_sidebar/1"
  attr :team_admin?, :boolean, default: false, doc: "adds View as member"

  @doc """
  The breadcrumbs and the member's name over every tab, with View as member for a team
  admin: the same header Your membership opens with.
  """
  def member_head(assigns) do
    ~H"""
    <.breadcrumbs>
      <:item label="Members" path={~p"/teams/#{@member.team}/members"} />
      <:item label={@member.name} />
    </.breadcrumbs>
    <.person_head
      id="member-head"
      class="mb-6"
      name={@member.name}
      photo={Web.MemberPhoto.path(@member.team, @member)}
      standing={@standing}
      facts={facts(@member, @last_attended_at, @member.team.timezone)}
    >
      <:actions :if={@team_admin?}>
        <.button
          id="view-as"
          href={~p"/teams/#{@member.team}/members/#{@member.id}/view-as"}
          method="post"
        >
          View as member
        </.button>
      </:actions>
    </.person_head>
    """
  end

  attr :member, :map, required: true
  attr :maps_app, :string, default: "google", doc: "the account's maps_app"

  attr :milestones, :list,
    required: true,
    doc: "the member's milestones, newest first, from load_sidebar/1"

  attr :team_admin?, :boolean, default: false, doc: "adds contact details and Actions"
  attr :fields?, :boolean, default: false, doc: "from load_sidebar/1: adds Change fields"
  attr :log_chore?, :boolean, default: false, doc: "from load_sidebar/1: adds Log chore"

  attr :standing, :any,
    default: :active,
    doc: "decides which Actions show"

  attr :tab, :atom, required: true, doc: "the current tab, which a refused letter returns to"

  # The header has the photo, role, joined, standing, and last attended, so the
  # sidebar is the member's ID, how to reach them, and D4H. Members see the ID and
  # milestones: other members' contact details stay with team admins (#440), blurred
  # until tapped so they aren't read off a shared screen.
  def sidebar_content(assigns) do
    ~H"""
    <dl>
      <dt>ID</dt>
      <dd>{@member.ref_id}</dd>
      <.contact_details
        :if={@team_admin?}
        member={@member}
        maps_app={@maps_app}
        standing={@standing}
      />
    </dl>
    <dl>
      <%!-- The latest, and the rest on the team's Milestones page (#389). --%>
      <dt>Milestones</dt>
      <.milestones_summary member={@member} milestones={@milestones} />

      <.member_actions
        :if={@team_admin?}
        member={@member}
        fields?={@fields?}
        log_chore?={@log_chore?}
        standing={@standing}
        tab={@tab}
      />
    </dl>
    """
  end

  attr :member, :map, required: true
  attr :fields?, :boolean, required: true
  attr :log_chore?, :boolean, required: true
  attr :standing, :any, required: true
  attr :tab, :atom, required: true

  # Details and the photo (#1028) change here on every team, and custom fields on every
  # team that has them (#705). A team on SAR Duty Records has no D4H to open.
  defp member_actions(assigns) do
    ~H"""
    <dt>Actions</dt>
    <dd>
      <ul id="member-actions" class="action-list">
        <li>
          <.a id="member-edit" navigate={~p"/teams/#{@member.team}/members/#{@member.id}/edit"}>Change member</.a>
        </li>
        <li>
          <.a
            id="member-change-photo"
            navigate={~p"/teams/#{@member.team}/members/#{@member.id}/photo"}
          >{photo_label(@member)}</.a>
        </li>
        <li :if={@log_chore?}>
          <.a
            id="member-actions-log-chore"
            navigate={~p"/teams/#{@member.team}/chores/new?#{[member: @member.id]}"}
          >Log chore</.a>
        </li>
        <li :if={Standing.adds_time?(@standing)}>
          <.a
            id="member-actions-add-away"
            navigate={~p"/teams/#{@member.team}/members/#{@member.id}/standing/away/new"}
          >Add away period</.a>
        </li>
        <li :if={Standing.adds_time?(@standing)}>
          <.a
            id="member-actions-record-check-in"
            navigate={~p"/teams/#{@member.team}/members/#{@member.id}/standing/check-ins/new"}
          >Record check-in</.a>
        </li>
        <li :if={@fields?}>
          <.a
            id="member-actions-change-fields"
            navigate={~p"/teams/#{@member.team}/members/#{@member.id}/fields/edit"}
          >Change fields</.a>
        </li>
        <li :if={MembershipLetter.allowed?(@member.team, @standing, :team_admin)}>
          <.a
            id="member-actions-membership-letter"
            href={~p"/teams/#{@member.team}/members/#{@member.id}/membership-letter?#{[tab: @tab]}"}
            method="post"
          >Download membership letter</.a>
        </li>
        <li :if={!D4H.records?(@member.team)}>
          <.a external={true} href={D4H.member_url(@member)}>Open in {D4H.service_name(@member.team)}</.a>
        </li>
      </ul>
    </dd>
    """
  end

  attr :member, :map, required: true
  attr :maps_app, :string, required: true
  attr :standing, :any, required: true

  defp contact_details(assigns) do
    ~H"""
    <dt>Email</dt>
    <dd>
      <.private id="member-private-email">
        <.email id="member-copy-email" email={@member.email} />
      </.private>
      <p :if={shut_out?(@member, @standing)} id="member-no-access" class="hint">
        No access in {D4H.service_name(@member.team)}, so they cannot log in.
      </p>
    </dd>
    <dt>Phone</dt>
    <dd id="member-phone">
      <.private id="member-private-phone">
        <.phone id="member-phone" phone={@member.phone} call_and_text class="mt-2" />
      </.private>
    </dd>
    <dt>Address</dt>
    <dd>
      <.private id="member-private-address">
        <.copy_button
          text={@member.address}
          id="member-copy-address"
          value={OpenInMaps.one_line(@member.address)}
          label="Copy address"
        />
      </.private>
      <%!-- No label: the member's name beside their address would leave SAR Duty. --%>
      <.open_in_maps id="member-maps" app={@maps_app} address={@member.address} />
    </dd>
    <%!-- Team admins only, so no member sees another's (#423). --%>
    <dt>Emergency contact</dt>
    <.emergency_contact id="member-emergency" contact={@member.primary_emergency_contact} />
    <%= if shown?(@member.secondary_emergency_contact) do %>
      <dt>Second emergency contact</dt>
      <.emergency_contact id="member-emergency-2" contact={@member.secondary_emergency_contact} />
    <% end %>
    """
  end

  # A retired or retiring member can't log in either, and their standing says so.
  defp shut_out?(_member, standing) when standing in [:retired, :retiring], do: false

  # Not a person hides Retiring, so good_standing?/2 asks the group.
  defp shut_out?(member, _standing) do
    member.team.member_logins and Member.no_access?(member) and
      Member.good_standing?(member, DateTime.utc_now())
  end

  attr :member, :map, required: true
  attr :milestones, :list, required: true

  defp milestones_summary(%{milestones: []} = assigns) do
    ~H"""
    <dd id="member-milestones">None</dd>
    """
  end

  defp milestones_summary(assigns) do
    assigns = assign(assigns, :latest, hd(assigns.milestones))

    ~H"""
    <dd id="member-milestones">
      {MilestoneList.title(@latest)} · {Format.date_long(@latest.on)}
      <%!-- The team's Milestones lists current members only, so a retired member's link would open everyone's. --%>
      <ul
        :if={length(@milestones) > 1 and Member.current?(@member, DateTime.utc_now())}
        class="action-list"
      >
        <li>
          <.a
            id="member-milestones-all"
            navigate={~p"/teams/#{@member.team}/milestones?member=#{@member.id}&when=all"}
          >{Format.count(length(@milestones), one: "%d milestone", many: "All %d milestones")}</.a>
        </li>
      </ul>
    </dd>
    """
  end

  attr :id, :string, required: true
  attr :contact, :map, default: nil, doc: "a member's emergency contact, maybe nil"

  defp emergency_contact(assigns) do
    ~H"""
    <dd id={@id}>
      <%= if shown?(@contact) do %>
        <.private id={"#{@id}-private"}>
          <span class="private-text">{contact_name(@contact)}</span>
          <span :for={{phone, i} <- Enum.with_index(phones(@contact))} class="block">
            <.phone id={"#{@id}-#{i}"} phone={phone} />
          </span>
          <.call_and_text
            :if={present?(@contact["primary_phone"])}
            id={@id}
            phone={@contact["primary_phone"]}
            class="mt-2"
          />
        </.private>
      <% else %>
        None
      <% end %>
    </dd>
    """
  end

  @doc "Whether an emergency contact has a name or a phone, so there is something to show."
  def shown?(contact),
    do: is_map(contact) and (present?(contact["name"]) or phones(contact) != [])

  defp present?(value), do: value not in [nil, ""]

  @doc ~S|"Sam Lee (Partner)", or just the name or the relation when that is all D4H has.|
  def contact_name(contact) do
    {name, relation} = {contact["name"], contact["relation"]}

    cond do
      present?(name) and present?(relation) -> "#{name} (#{relation})"
      present?(name) -> name
      true -> relation
    end
  end

  @doc "An emergency contact's phone numbers, as D4H has them."
  def phones(contact),
    do: Enum.filter([contact["primary_phone"], contact["secondary_phone"]], &present?/1)

  defp photo_label(%{has_photo: true}), do: "Change photo"
  defp photo_label(_member), do: "Add a photo"
end
