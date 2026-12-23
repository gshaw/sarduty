defmodule App.DataFixtures do
  alias App.Accounts.User
  alias App.AccountsFixtures
  alias App.Adapter.D4H
  alias App.Adapter.FileStore
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Certificate
  alias App.Model.CertificateFile
  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Model.Checklist
  alias App.Model.ChecklistItem
  alias App.Model.Chore
  alias App.Model.ChoreCategory
  alias App.Model.ChoreEvent
  alias App.Model.Endorsement
  alias App.Model.EndorsementQualification
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentUsage
  alias App.Model.Form
  alias App.Model.FormPage
  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.GroupRule
  alias App.Model.Member
  alias App.Model.MemberAwayPeriod
  alias App.Model.MemberCard
  alias App.Model.MemberPhoto
  alias App.Model.MemberQualificationAward
  alias App.Model.Organization
  alias App.Model.PublishedPDF
  alias App.Model.Qualification
  alias App.Model.RecordFile
  alias App.Model.Tag
  alias App.Model.TaxCreditLetter
  alias App.Model.Team
  alias App.Model.TeamNotification
  alias App.Model.Template
  alias App.Model.TemplateGroup
  alias App.Model.TemplateItem
  alias App.Model.TemplateTag
  alias App.Operation.GetMembershipLetter
  alias App.Operation.SaveChecklist
  alias App.Operation.SaveTeamNotification
  alias App.Repo

  require Ecto.Query

  # The Features switches. The first three are on, like a team that uses them, though each
  # is off on a new team; the rest are off, and a test that needs one turns it on.
  @features %{
    id_cards_enabled: true,
    whiteboard_enabled: true,
    travel_enabled: true,
    every_member_card: false,
    member_photos_enabled: false,
    files_enabled: false,
    checklists_enabled: false,
    membership_letters_enabled: false
  }

  def team_fixture(attrs \\ %{}) do
    unique = System.unique_integer([:positive])
    {features, attrs} = Map.split(attrs, Map.keys(@features))
    name = Map.get(attrs, :name, "Team #{unique}")

    params =
      Map.merge(
        %{
          name: name,
          legal_name: name,
          abbreviated_name: "TEAM",
          subdomain: "team#{unique}",
          d4h_team_id: unique,
          d4h_api_host: "api.team-manager.ca.d4h.com",
          mailing_address: "123 Main St",
          lat: 49.2,
          lng: -123.1,
          timezone: "America/Vancouver"
        },
        attrs
      )

    params
    |> Team.insert!()
    |> Ecto.Changeset.change(Map.merge(@features, features))
    |> Repo.update!()
  end

  @doc """
  An organization with a logo in the file store, and these teams as members.
  `logo: nil` in `attrs` gives it none.
  """
  def organization_fixture(teams \\ [], attrs \\ %{}) do
    unique = System.unique_integer([:positive])
    {logo, attrs} = Map.pop(attrs, :logo, png_fixture(200, 200))

    organization =
      %Organization{
        name: "Example Association #{unique}",
        short_name: "EXA",
        slug: "exa-#{unique}"
      }
      |> Map.merge(attrs)
      |> Repo.insert!()

    organization =
      if logo do
        :ok = organization |> Organization.logo_key() |> FileStore.put(logo, "image/png")
        Organization.put_logo_at!(organization, DateTime.utc_now())
      else
        organization
      end

    ids = Enum.map(teams, & &1.id)

    Team
    |> Ecto.Query.where([t], t.id in ^ids)
    |> Repo.update_all(set: [organization_id: organization.id])

    organization
  end

  @doc """
  An organization's form (#950), or a team's own (#1083), inserted directly with the test
  form's text and a stand-in page, or `page:` in `attrs`, so it isn't checked. Off
  unless `attrs` sets `state:`.
  """
  def form_fixture(owner, attrs \\ %{}) do
    {page, attrs} = Map.pop(attrs, :page, "%PDF-1.7 a stand-in page")
    text = File.read!("test/support/fixtures/forms/task_report.txt")

    owner_id =
      case owner do
        %Organization{id: id} -> %{organization_id: id}
        %Team{id: id} -> %{team_id: id}
      end

    form =
      %Form{
        name: "Task report",
        about: "A made-up agency's task report, for tests.",
        text: text,
        page_sha256: Form.sha256(page)
      }
      |> Map.merge(owner_id)
      |> Map.merge(attrs)
      |> Repo.insert!()

    # `page: nil` is a form with a layout, which has none.
    if page, do: Repo.insert!(%FormPage{form_id: form.id, bytes: page})
    form
  end

  @doc "An organization admin (#512), inserted directly, so any email works."
  def organization_admin_fixture(%Organization{} = organization, email, attrs \\ %{}) do
    %App.Model.OrganizationAdmin{organization_id: organization.id, email: String.downcase(email)}
    |> Map.merge(attrs)
    |> Repo.insert!()
  end

  @doc "A note on the team's whiteboard (#515), live for a week unless `archived_at` says."
  def whiteboard_note_fixture(%Team{} = team, attrs \\ %{}) do
    now = DateTime.utc_now(:second)

    %App.Model.WhiteboardNote{
      team_id: team.id,
      d4h_whiteboard_note_id: System.unique_integer([:positive]),
      text: "Pager test Sunday at 10:00.",
      archived_at: DateTime.add(now, 7, :day),
      d4h_created_at: DateTime.add(now, -1, :day)
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  @doc "A copy of one of the team's safety reports (#841), accepted unless told otherwise."
  def safety_report_fixture(%Team{} = team, attrs \\ %{}) do
    %App.Model.SafetyReport{
      team_id: team.id,
      d4h_safety_report_id: System.unique_integer([:positive]),
      status: :accepted,
      starts_at: ~U[2026-10-30 23:20:00Z],
      description: "Slipped on wet rock on the descent.",
      custom_values: %{}
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  @doc "A copy of one of the organization's safety report categories (#841)."
  def safety_report_category_fixture(%Team{} = team, attrs \\ %{}) do
    %App.Model.SafetyReportCategory{
      team_id: team.id,
      d4h_category_id: System.unique_integer([:positive]),
      title: "Near Miss"
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  @doc "A copy of one of the organization's safety report severities (#841)."
  def safety_report_severity_fixture(%Team{} = team, attrs \\ %{}) do
    %App.Model.SafetyReportSeverity{
      team_id: team.id,
      d4h_severity_id: System.unique_integer([:positive]),
      title: "Minor",
      score: 1
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  @doc "A copy of one of the team's location bookmarks (#614), the sync's row."
  def location_bookmark_fixture(%Team{} = team, attrs \\ %{}) do
    %App.Model.LocationBookmark{
      team_id: team.id,
      d4h_location_bookmark_id: System.unique_integer([:positive]),
      title: "Hall",
      address: "17543 20 Ave, Surrey",
      coordinate: "49.03879,-122.73734"
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  @doc "A team with member logins on (#156), so its current members may log in."
  def member_logins_team_fixture(attrs \\ %{}) do
    # Chores (#341) and certificates (#493) need their own settings too; tests of them
    # use this team.
    attrs
    |> team_fixture()
    |> Ecto.Changeset.change(
      member_logins: true,
      chores_enabled: true,
      certificates_enabled: true
    )
    |> Repo.update!()
  end

  @doc "A team with member logins on, a member on it, and that member's user."
  def member_with_login_fixture(attrs \\ %{}) do
    team = member_logins_team_fixture()
    member = team |> member_fixture(Map.merge(%{d4h_permission: 2}, attrs)) |> Repo.preload(:team)
    user = AccountsFixtures.user_fixture(%{email: member.email})
    %{team: team, member: member, user: user}
  end

  @doc """
  Now, this year in the team's time zone, and `mid_year`: earlier this year, an hour ago
  or the second the year began, which is never after now. Only rows that have started
  count as attended.
  """
  def this_year_fixture(team) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    year = Service.YearRange.year_in(now, team.timezone)
    {start_of_year, _finish} = Service.YearRange.bounds(year, team.timezone)
    mid_year = Enum.max([DateTime.add(now, -1, :hour), start_of_year], DateTime)
    %{year: year, mid_year: mid_year, now: now}
  end

  @doc """
  The team with a signer and their title, which a tax credit letter needs before it can
  be published (#995). The fixture team has its mailing address already.
  """
  def signer_fixture(%Team{} = team) do
    team
    |> Ecto.Changeset.change(authorized_by_name: "Alex Chen", authorized_by_title: "President")
    |> Repo.update!()
  end

  @doc "The team with membership letters on for members (#1260), and what one needs."
  def membership_letters_fixture(%Team{} = team) do
    team
    |> signer_fixture()
    |> Ecto.Changeset.change(member_logins: true, membership_letters_enabled: true)
    |> Repo.update!()
  end

  @doc "The member's membership letter for today (#1260), published by a team admin."
  def membership_letter_fixture(%Team{} = team, %Member{} = member) do
    admin = AccountsFixtures.user_fixture()

    {:ok, letter} =
      GetMembershipLetter.call(team, member, :team_admin, admin, DateTime.utc_now())

    letter
  end

  @doc "PNG bytes of a plain image, as D4H sends a photo or logo."
  def png_fixture(width, height) do
    width |> Image.new!(height, color: :steelblue) |> Image.write!(:memory, suffix: ".png")
  end

  @doc "The team with `bytes` as its logo in the file store. Call from a test."
  def team_logo_fixture(team, bytes \\ "png bytes") do
    remove_stored_logo_on_exit(team)
    :ok = team |> Team.logo_key() |> FileStore.put(bytes)
    Team.put_logo_at!(team, DateTime.utc_now())
  end

  @doc """
  Removes the logo a test saves for the team when the test exits. The sandbox gives its id
  to the next test's team, and a file in the store would stay.
  """
  def remove_stored_logo_on_exit(team),
    do: ExUnit.Callbacks.on_exit(fn -> team |> Team.logo_key() |> FileStore.delete() end)

  @doc """
  Makes every email fail until the test ends, as Cloudflare refusing it. It changes the
  app's config, so only a test that isn't async may use it.
  """
  def refusing_mailer_fixture do
    original = Application.get_env(:sarduty, App.Mailer)
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:sarduty, App.Mailer, original) end)

    Application.put_env(:sarduty, App.Mailer,
      adapter: App.Adapter.CloudflareEmail,
      account_id: "test",
      api_token: "test",
      req_options: [plug: {Req.Test, App.Adapter.CloudflareEmail}, retry: false]
    )

    Req.Test.stub(App.Adapter.CloudflareEmail, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"success" => false})
    end)
  end

  def make_admin(user) do
    user
    |> Ecto.Changeset.change(%{is_admin: true})
    |> Repo.update!()
  end

  @doc "A team, and a user who reaches it as a D4H Owner with the same email."
  def user_with_team_fixture(attrs \\ %{}) do
    user = AccountsFixtures.user_fixture()
    team = team_fixture(Map.get(attrs, :team, %{}))
    manager_fixture(team, %{email: user.email})
    %{user: user, team: team}
  end

  @doc "Makes `team` a Try a demo copy (#857), a visitor's unless `kind` says :test."
  def demo_team_fixture(%Team{} = team, attrs \\ %{}) do
    Repo.insert!(%App.Model.DemoTeam{
      team_id: team.id,
      second_team_id: attrs[:second_team_id],
      kind: Map.get(attrs, :kind, :visitor),
      name: Map.get(attrs, :name, "Morgan Visitor"),
      user_id: attrs[:user_id],
      expires_at: DateTime.utc_now(:second) |> DateTime.add(3, :day)
    })
  end

  @doc "The same, for a team on SAR Duty Records (docs/records.md)."
  def records_team_with_user_fixture(attrs \\ %{}) do
    team_attrs = Map.merge(%{d4h_api_host: D4H.records_host()}, attrs)
    user_with_team_fixture(%{team: team_attrs})
  end

  @doc """
  A team admin who has logged in, picked as a team contact: Get help's (#780, #847).
  Returns the team.
  """
  def team_contact_fixture(%Team{} = team, attrs \\ %{}) do
    contact = logged_in_manager_fixture(team, attrs)
    %{pick_ids: ids} = TeamNotification.get_setting(team, :get_help)
    {:ok, team} = SaveTeamNotification.save(team, :get_help, :picked, [contact.id | ids])
    team
  end

  @doc """
  A team admin whose login has opened a team page, so notifications can go to them
  (Member.get_notified_managers/2).
  """
  def logged_in_manager_fixture(%Team{} = team, attrs \\ %{}) do
    manager = manager_fixture(team, attrs)
    seen = DateTime.utc_now(:second)

    email = String.trim(manager.email)

    case Repo.get_by(User, email: email) do
      nil -> AccountsFixtures.user_fixture(%{email: email, last_seen_at: seen})
      user -> user |> Ecto.Changeset.change(last_seen_at: seen) |> Repo.update!()
    end

    manager
  end

  @doc "A member D4H makes an Owner, so a user with their email manages the team."
  def manager_fixture(%Team{} = team, attrs \\ %{}) do
    member_fixture(team, Map.merge(%{d4h_permission: 0, d4h_status: "OPERATIONAL"}, attrs))
  end

  def activity_fixture(%Team{} = team, attrs \\ %{}) do
    unique = System.unique_integer([:positive])
    started_at = DateTime.utc_now() |> DateTime.truncate(:second)
    finished_at = DateTime.add(started_at, 3600, :second)

    params =
      Map.merge(
        %{
          team_id: team.id,
          d4h_activity_id: unique,
          ref_id: "A#{unique}",
          tracking_number: "TRK#{unique}",
          is_published: false,
          title: "Activity #{unique}",
          description: "Test activity",
          address: "123 Main St",
          coordinate: "49.1,-123.1",
          activity_kind: "exercise",
          hours_kind: "primary",
          started_at: started_at,
          finished_at: finished_at,
          tags: ["Primary Hours"]
        },
        attrs
      )

    # The refresh sets `deleted_at` itself; the changeset never casts it.
    {deleted_at, params} = Map.pop(params, :deleted_at)
    activity = Activity.insert!(params)

    if deleted_at,
      do: activity |> Ecto.Changeset.change(deleted_at: deleted_at) |> Repo.update!(),
      else: activity
  end

  # `not_a_person` is set in SAR Duty, not copied from D4H, so it skips the changeset.
  def member_fixture(%Team{} = team, attrs \\ %{}) do
    unique = System.unique_integer([:positive])
    {not_a_person, attrs} = Map.pop(attrs, :not_a_person, false)
    # Most tests issue cards, which need a photo (#1012).
    {has_photo, attrs} = Map.pop(attrs, :has_photo, true)

    params =
      Map.merge(
        %{
          team_id: team.id,
          d4h_member_id: unique,
          ref_id: "M#{unique}",
          name: "Member #{unique}",
          email: "member#{unique}@example.com",
          phone: "555-000-#{unique}",
          address: "123 Main St",
          position: "Responder",
          joined_at: DateTime.utc_now() |> DateTime.truncate(:second)
        },
        attrs
      )

    params
    |> Member.insert!()
    |> Ecto.Changeset.change(not_a_person: not_a_person, has_photo: has_photo)
    |> Repo.update!()
  end

  # The row starts and ends with its activity, as D4H's do unless someone edits them.
  def attendance_fixture(%Activity{} = activity, %Member{} = member, attrs \\ %{}) do
    unique = System.unique_integer([:positive])

    params =
      Map.merge(
        %{
          activity_id: activity.id,
          member_id: member.id,
          d4h_attendance_id: unique,
          duration_in_minutes: 60,
          started_at: activity.started_at,
          finished_at: activity.finished_at,
          status: "attending"
        },
        attrs
      )

    Attendance.insert!(params)
  end

  def qualification_fixture(%Team{} = team, attrs \\ %{}) do
    unique = System.unique_integer([:positive])

    params =
      Map.merge(
        %{
          team_id: team.id,
          d4h_qualification_id: unique,
          title: "Qualification #{unique}"
        },
        attrs
      )

    Qualification.insert!(params)
  end

  def qualification_award_fixture(
        %Qualification{} = qualification,
        %Member{} = member,
        attrs \\ %{}
      ) do
    unique = System.unique_integer([:positive])

    params =
      Map.merge(
        %{
          qualification_id: qualification.id,
          member_id: member.id,
          d4h_award_id: unique,
          starts_at: DateTime.utc_now() |> DateTime.truncate(:second),
          ends_at: nil
        },
        attrs
      )

    MemberQualificationAward.insert!(params)
  end

  @doc "An award with a certificate in D4H (#314), document 77 unless given another."
  def certificate_award_fixture(%Team{} = team, %Member{} = member, attrs \\ %{}) do
    qualification = qualification_fixture(team, %{title: "Standard First Aid"})
    award = qualification_award_fixture(qualification, member, attrs)
    document_id = Map.get(attrs, :d4h_document_id, 77)
    MemberQualificationAward.set_documents([{award.id, document_id}])
    %{award | d4h_document_id: document_id}
  end

  def group_fixture(%Team{} = team, attrs \\ %{}) do
    unique = System.unique_integer([:positive])

    params =
      Map.merge(
        %{
          team_id: team.id,
          d4h_group_id: unique,
          title: "Group #{unique}"
        },
        attrs
      )

    Group.insert!(params)
  end

  def group_member_fixture(%Group{} = group, %Member{} = member) do
    GroupMember.insert!(%{
      group_id: group.id,
      member_id: member.id,
      d4h_group_membership_id: System.unique_integer([:positive])
    })
  end

  @doc "An away period for the member (#366), its days on the team's clock."
  def away_period_fixture(%Member{} = member, starts_on, ends_on, attrs \\ %{}) do
    %MemberAwayPeriod{
      team_id: member.team_id,
      member_id: member.id,
      starts_on: starts_on,
      ends_on: ends_on,
      reason: "Leave"
    }
    |> struct(attrs)
    |> Repo.insert!()
  end

  @doc "An off call time (#1267), from yesterday to tomorrow unless told otherwise."
  def off_call_time_fixture(%Member{} = member, attrs \\ %{}) do
    now = DateTime.utc_now(:second)

    %App.Model.OffCallTime{
      team_id: member.team_id,
      member_id: member.id,
      type: :off,
      starts_at: DateTime.add(now, -1, :day),
      ends_at: DateTime.add(now, 1, :day)
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  @doc "An off call time every week (#1267): weekdays, 07:00 to 16:00, for 3 months unless told otherwise."
  def weekly_off_call_time_fixture(%Member{} = member, attrs \\ %{}) do
    weekly = %{
      starts_at: nil,
      ends_at: nil,
      days: [1, 2, 3, 4, 5],
      start_time: ~T[07:00:00],
      finish_time: ~T[16:00:00],
      last_on: Date.add(Date.utc_today(), 90)
    }

    off_call_time_fixture(member, Map.merge(weekly, attrs))
  end

  @doc """
  What D4H had for the member last time (#1267): `times` are off call times, and `attrs`
  the list's own fields.
  """
  def d4h_off_call_list_fixture(%Member{} = member, times, attrs \\ %{}) do
    times =
      for time <- times,
          do:
            struct!(
              App.Model.D4HOffCallTime,
              Map.take(time, [:type, :starts_at, :ends_at, :note, :d4h_repeat_id])
            )

    %App.Model.D4HOffCallList{
      team_id: member.team_id,
      member_id: member.id,
      read_at: DateTime.utc_now(:second),
      times: times
    }
    |> struct!(attrs)
    |> Repo.insert!()
  end

  def endorsement_fixture(%Team{} = team, attrs \\ %{}) do
    {on_card, attrs} = Map.pop(attrs, :on_card, false)
    attrs = Map.put_new(attrs, :name, "Endorsement #{System.unique_integer([:positive])}")
    {:ok, endorsement} = Endorsement.insert(team, attrs)
    endorsement |> Ecto.Changeset.change(on_card: on_card) |> Repo.update!()
  end

  def endorsement_qualification_fixture(
        %Endorsement{} = endorsement,
        %Qualification{} = qualification
      ),
      do: EndorsementQualification.insert!(endorsement, qualification.d4h_qualification_id)

  @doc "A rule on `group` with one group or endorsement: In unless `kind` says Not in."
  def group_rule_fixture(%Group{} = group, target, kind \\ :in) do
    {:ok, rule} = GroupRule.add!(group, kind, target)
    rule
  end

  def member_card_fixture(%Member{} = member, attrs \\ %{}) do
    %MemberCard{
      team_id: member.team_id,
      member_id: member.id,
      code: MemberCard.generate_code(),
      serial_number: "member-#{member.id}"
    }
    |> Map.merge(attrs)
    |> Repo.insert!()
  end

  @doc """
  The id of the card an ID card email's link names (#952), or nil. A token is signed
  with the time, so compare cards, never links.
  """
  def emailed_card_id(%Swoosh.Email{text_body: text}) do
    with [_, token] <- Regex.run(~r{/cards/(\S+)}, text),
         %MemberCard{id: id} <- Web.CardLinks.find_card(token),
         do: id
  end

  @doc """
  A tax credit letter, published with a stand-in PDF (#918, #970), since printing takes a
  while: a published PDF with its member loaded. `code` sets its ID; it's new by
  default. `primary_minutes` and `secondary_minutes` are
  the hours it keeps; without them it kept none, as an old letter. `email_status` and
  `inserted_at` set those. Its verify page shows the name, year,
  and any hours.
  """
  def tax_credit_letter_fixture(%Member{} = member, attrs \\ %{}) do
    attrs = Map.new(attrs)
    code = Map.get(attrs, :code, PublishedPDF.generate_code())
    year = Map.get(attrs, :year, Date.utc_today().year - 1)

    printed =
      letter_printed(member, code, year, {attrs[:primary_minutes], attrs[:secondary_minutes]})

    {:ok, letter} =
      PublishedPDF.publish(
        %{
          team_id: member.team_id,
          name: TaxCreditLetter.name(),
          subject: TaxCreditLetter.subject(member.id, year),
          code: code,
          member_id: member.id,
          year: year
        },
        printed,
        attrs[:current_id]
      )

    letter
    |> Ecto.Changeset.change(Map.take(attrs, [:email_status, :inserted_at]))
    |> Repo.update!()
    |> Map.put(:member, member)
  end

  defp letter_printed(member, code, year, minutes) do
    keep =
      case minutes do
        {nil, nil} -> %{}
        {primary, secondary} -> %{"hours.primary" => primary, "hours.secondary" => secondary}
      end

    %{
      attachment: %{
        content: "%PDF-1.7 test letter #{code}",
        title: "#{year} test letter",
        filename: "#{year}_test_letter.pdf"
      },
      keep: keep,
      shows: letter_shows(member, year, minutes)
    }
  end

  defp letter_shows(member, year, minutes) do
    hours =
      case minutes do
        {primary, secondary} when is_integer(primary) and is_integer(secondary) ->
          [
            {"Primary hours", primary},
            {"Secondary hours", secondary},
            {"Total hours", primary + secondary}
          ]

        _none ->
          []
      end

    [%{"label" => "Name", "text" => member.name}, %{"label" => "Year", "text" => "#{year}"}] ++
      for {label, minutes} <- hours,
          do: %{"label" => label, "text" => Service.Format.duration(minutes)}
  end

  @doc """
  A D4H custom field copied for the team (#681): an incident text field unless `attrs`
  say otherwise. `d4h_custom_field_id` defaults to a unique number.
  """
  def custom_field_fixture(%Team{} = team, attrs \\ %{}) do
    params =
      Map.merge(
        %{
          team_id: team.id,
          d4h_custom_field_id: System.unique_integer([:positive]),
          target: "incident",
          title: "Field",
          field_type: "text",
          inserted_at: DateTime.utc_now(),
          updated_at: DateTime.utc_now()
        },
        attrs
      )

    App.Model.CustomField |> struct!(params) |> Repo.insert!()
  end

  @doc "One of D4H's resource bundles (#872), for a custom field's `bundle_id`."
  def custom_field_bundle_fixture(%Team{} = team, attrs \\ %{}) do
    params =
      Map.merge(
        %{
          team_id: team.id,
          d4h_bundle_id: System.unique_integer([:positive]),
          target: "incident",
          title: "KMS Data",
          owner_type: "Organisation",
          owner_id: 7
        },
        attrs
      )

    App.Model.CustomFieldBundle |> struct!(params) |> Repo.insert!()
  end

  def equipment_item_fixture(%Team{} = team, attrs \\ %{}) do
    unique = System.unique_integer([:positive])

    params =
      Map.merge(
        %{
          team_id: team.id,
          d4h_equipment_id: unique,
          title: "Item #{unique}",
          item_type: "equipment",
          kind: "Radio",
          status: "operational",
          location_title: "Yard"
        },
        attrs
      )

    %EquipmentItem{} |> EquipmentItem.build_changeset(params) |> Repo.insert!()
  end

  @doc """
  A checklist (#407), covering `items` by name unless `covers` says a category or model.
  `lines` as the form takes them, one a line.
  """
  def checklist_fixture(%Team{} = team, attrs \\ %{}) do
    {items, attrs} = Map.pop(attrs, :items, [])

    {lines, attrs} =
      Map.pop(attrs, :lines, "# Outside\nTires: pressure and tread\nLights, signals, and horn")

    {:ok, parsed} = SaveChecklist.parse_lines(lines, Map.get(attrs, :contents, false))

    defaults = %{
      team_id: team.id,
      name: "Checklist #{System.unique_integer([:positive])}",
      lines: parsed,
      readings: [],
      covers: :items,
      how_often: :every_week,
      how_often_set_at: DateTime.utc_now(),
      everyone: true
    }

    checklist = Checklist |> struct!(Map.merge(defaults, attrs)) |> Repo.insert!()

    for item <- items,
        do:
          Repo.insert!(%ChecklistItem{
            team_id: team.id,
            checklist_id: checklist.id,
            equipment_item_id: item.id
          })

    checklist
  end

  @doc """
  A check of `item` on `checklist` by `member`, every line OK unless `answers` says, by
  line text, as `{answer, note}`. A Problem opens a problem.
  """
  def check_fixture(item, checklist, member, attrs \\ %{}) do
    {answers, attrs} = Map.pop(attrs, :answers, %{})
    {at, attrs} = Map.pop(attrs, :at, DateTime.utc_now())

    defaults = %{
      team_id: item.team_id,
      equipment_item_id: item.id,
      checklist_id: checklist.id,
      member_id: member.id,
      checklist_name: checklist.name,
      readings: [],
      inserted_at: at,
      updated_at: at
    }

    check = Check |> struct!(Map.merge(defaults, attrs)) |> Repo.insert!()

    for {line, position} <- Enum.with_index(checklist.lines),
        do: check_answer_fixture(check, line, position, answers)

    check
  end

  def many_check_lines(check, n) do
    rows =
      for i <- 1..n,
          do: %{
            team_id: check.team_id,
            check_id: check.id,
            position: 1_000 + i,
            heading: false,
            text: "Line #{i}",
            answer: :ok,
            out_of_service: false
          }

    rows |> Enum.chunk_every(1_000) |> Enum.each(&Repo.insert_all(CheckAnswer, &1))
  end

  defp check_answer_fixture(check, %{"heading" => true, "text" => text}, position, _answers) do
    Repo.insert!(%CheckAnswer{
      team_id: check.team_id,
      check_id: check.id,
      position: position,
      heading: true,
      text: text
    })
  end

  defp check_answer_fixture(check, %{"text" => text}, position, answers) do
    {answer, note} = Map.get(answers, text, {:ok, nil})

    problem =
      if answer == :problem,
        do:
          Repo.insert!(%EquipmentProblem{
            team_id: check.team_id,
            equipment_item_id: check.equipment_item_id,
            check_id: check.id,
            line_text: text,
            line_key: Checklist.line_key(text),
            note: note,
            inserted_at: check.inserted_at,
            updated_at: check.inserted_at
          })

    Repo.insert!(%CheckAnswer{
      team_id: check.team_id,
      check_id: check.id,
      position: position,
      text: text,
      answer: answer,
      note: note,
      equipment_problem_id: problem && problem.id
    })
  end

  def equipment_usage_fixture(%Activity{} = activity, %EquipmentItem{} = item, attrs \\ %{}) do
    params =
      Map.merge(
        %{
          team_id: activity.team_id,
          activity_id: activity.id,
          equipment_item_id: item.id,
          d4h_equipment_usage_id: System.unique_integer([:positive]),
          minutes: 120
        },
        attrs
      )

    %EquipmentUsage{} |> EquipmentUsage.build_changeset(params) |> Repo.insert!()
  end

  def template_fixture(%Team{} = team, title \\ "Truck 1", items \\ [], tags \\ [], groups \\ []) do
    template_items =
      for {item, minutes} <- items,
          do: %TemplateItem{equipment_item_id: item.id, minutes: minutes}

    template_tags = for tag <- tags, do: %TemplateTag{tag_id: tag.id}
    template_groups = for group <- groups, do: %TemplateGroup{group_id: group.id}

    Repo.insert!(%Template{
      team_id: team.id,
      title: title,
      template_items: template_items,
      template_tags: template_tags,
      template_groups: template_groups
    })
  end

  def tag_fixture(%Team{} = team, title) do
    Repo.insert!(%Tag{
      team_id: team.id,
      d4h_tag_id: System.unique_integer([:positive]),
      title: title
    })
  end

  def chore_category_fixture(%Team{} = team, attrs \\ %{}) do
    %ChoreCategory{team_id: team.id, title: "Equipment maintenance", hours: :primary}
    |> Map.merge(attrs)
    |> Repo.insert!()
  end

  @doc "A waiting chore of `member`'s, done yesterday on the team's clock."
  def chore_fixture(%Member{} = member, %ChoreCategory{} = category, attrs \\ %{}) do
    team = Repo.get!(Team, member.team_id)
    today = Service.Period.today(DateTime.utc_now(), team.timezone)

    %Chore{
      team_id: member.team_id,
      member_id: member.id,
      chore_category_id: category.id,
      date: Date.add(today, -1),
      minutes: 60,
      description: "Truck 1 wash"
    }
    |> Map.merge(attrs)
    |> Repo.insert!()
  end

  @doc """
  A chore activity (#575): a D4H event that lasts no time, SAR Duty's chore event for it,
  and an accepted chore of `minutes` for each entry, each by a new member. `attrs` go on
  the activity.
  """
  def chore_activity_fixture(%Team{} = team, minutes, attrs \\ %{}) do
    category = chore_category_fixture(team)
    start = DateTime.utc_now() |> DateTime.add(-1, :day) |> DateTime.truncate(:second)

    activity =
      activity_fixture(
        team,
        Map.merge(
          %{
            title: "Chores: Equipment maintenance",
            activity_kind: "event",
            started_at: start,
            finished_at: start
          },
          attrs
        )
      )

    event =
      Repo.insert!(%ChoreEvent{
        team_id: team.id,
        chore_category_id: category.id,
        month: Date.beginning_of_month(DateTime.to_date(start)),
        d4h_activity_id: activity.d4h_activity_id
      })

    for m <- minutes do
      team
      |> member_fixture()
      |> chore_fixture(category, %{minutes: m, status: :accepted, chore_event_id: event.id})
    end

    activity
  end

  @doc """
  `team`'s chore event for `activity`'s D4H id, which makes it a chore activity (#575)
  when the activity is the team's own.
  """
  def chore_event_fixture(%Team{} = team, %Activity{} = activity) do
    Repo.insert!(%ChoreEvent{
      team_id: team.id,
      chore_category_id: chore_category_fixture(team).id,
      month: Date.beginning_of_month(DateTime.to_date(activity.started_at)),
      d4h_activity_id: activity.d4h_activity_id
    })
  end

  @doc "A certificate the member sent (#493), waiting, with a small PDF as its file."
  def certificate_fixture(%Member{} = member, %Qualification{} = qualification, attrs \\ %{}) do
    certificate =
      %Certificate{
        team_id: member.team_id,
        member_id: member.id,
        qualification_id: qualification.id,
        starts_on: ~D[2026-10-18],
        ends_on: ~D[2029-10-18],
        file_name: "first-aid.pdf",
        content_type: "application/pdf",
        file_size: 9
      }
      |> Map.merge(attrs)
      |> Repo.insert!()

    if certificate.status == :waiting, do: CertificateFile.put!(certificate, "%PDF-1.7\n")
    certificate
  end

  @doc """
  A photo `member` added of themselves (#1029): 800 × 600, placed on the middle square,
  waiting with its file unless `attrs` say it was decided. With a `cleaned_width` and
  `cleaned_height` it keeps a cleaned-up photo that size too (#1031).
  """
  def member_photo_fixture(%Member{} = member, attrs \\ %{}) do
    photo =
      %MemberPhoto{
        team_id: member.team_id,
        member_id: member.id,
        files_token: FileStore.new_token(),
        width: 800,
        height: 600
      }
      |> Map.merge(attrs)
      |> Repo.insert!()

    if photo.status == :waiting do
      {:ok, taken} = 800 |> png_fixture(600) |> Service.MemberPhoto.prepare()
      :ok = photo |> MemberPhoto.file_key(:taken) |> FileStore.put(taken.bytes, "image/jpeg")

      if photo.cleaned_width do
        {:ok, cleaned} =
          photo.cleaned_width
          |> png_fixture(photo.cleaned_height)
          |> Service.MemberPhoto.prepare()

        :ok =
          photo |> MemberPhoto.file_key(:cleaned) |> FileStore.put(cleaned.bytes, "image/jpeg")
      end
    end

    photo
  end

  @doc """
  A file on `activity` (#1184), with its variants in the file store. A 60 × 40 photo
  unless `bytes:` says otherwise, such as pdf_fixture/1's, from nobody unless
  `member_id:` or `added_by_user_id:` says who added it. `name:` is what it was picked
  as, and `inserted_at:` when it was added.
  """
  def record_file_fixture(record, attrs \\ %{}) do
    {bytes, attrs} = Map.pop_lazy(attrs, :bytes, fn -> png_fixture(60, 40) end)
    {name, attrs} = Map.pop(attrs, :name, "Photo.png")
    {:ok, prepared} = Service.RecordFile.prepare(bytes, name)

    file =
      record
      |> file_on()
      |> RecordFile.prepared(prepared)
      |> Map.merge(attrs)
      |> Repo.insert!()

    for {variant, key} <- RecordFile.keys(file),
        do: :ok = FileStore.put(key, Map.fetch!(prepared.files, variant))

    file
  end

  defp file_on(%Activity{} = a), do: %RecordFile{team_id: a.team_id, activity_id: a.id}

  defp file_on(%EquipmentItem{} = item),
    do: %RecordFile{team_id: item.team_id, equipment_item_id: item.id}

  defp file_on(%EquipmentModel{} = model),
    do: %RecordFile{team_id: model.team_id, equipment_model_id: model.id}

  @doc "What the file store has for each of the file's variants: `{:ok, bytes}` or `{:error, :not_found}`."
  def record_file_bytes(%RecordFile{} = file),
    do: for({_variant, key} <- RecordFile.keys(file), do: FileStore.get(key))

  @doc "A PDF of `pages` plain pages, made by Typst."
  def pdf_fixture(pages \\ 1) do
    source = Enum.map_join(1..pages, "\n#pagebreak()\n", &"Page #{&1}")
    {:ok, pdf} = Service.Typst.compile("#set page(width: 4in, height: 3in)\n" <> source)
    pdf
  end

  @doc """
  JPEG bytes of a plain image that says where it was taken and with what, as a phone's
  photo does: an Exif block with the camera's make, "Canon", and a latitude and
  longitude near Squamish.
  """
  def located_jpeg_fixture(width, height) do
    <<0xFF, 0xD8, rest::binary>> =
      width |> Image.new!(height, color: :steelblue) |> Image.write!(:memory, suffix: ".jpg")

    exif = "Exif\0\0" <> tiff_with_location()
    <<0xFF, 0xD8, 0xFF, 0xE1, byte_size(exif) + 2::16, exif::binary, rest::binary>>
  end

  # A little-endian TIFF: the first directory names the make and points at the GPS one.
  defp tiff_with_location do
    # 8 for the header, 30 for the first directory, and 54 for the GPS one.
    make_at = 8 + 30 + 54
    latitude_at = make_at + 6
    longitude_at = latitude_at + 24

    header = <<"II", 42::little-16, 8::little-32>>

    first =
      <<2::little-16>> <>
        exif_entry(0x010F, 2, 6, <<make_at::little-32>>) <>
        exif_entry(0x8825, 4, 1, <<8 + 30::little-32>>) <> <<0::little-32>>

    gps =
      <<4::little-16>> <>
        exif_entry(1, 2, 2, "N\0\0\0") <>
        exif_entry(2, 5, 3, <<latitude_at::little-32>>) <>
        exif_entry(3, 2, 2, "W\0\0\0") <>
        exif_entry(4, 5, 3, <<longitude_at::little-32>>) <> <<0::little-32>>

    header <> first <> gps <> "Canon\0" <> rationals([49, 42, 6]) <> rationals([123, 9, 21])
  end

  defp exif_entry(tag, type, count, value),
    do: <<tag::little-16, type::little-16, count::little-32, value::binary>>

  defp rationals(numbers), do: for(n <- numbers, into: <<>>, do: <<n::little-32, 1::little-32>>)
end
