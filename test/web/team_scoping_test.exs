defmodule Web.TeamScopingTest do
  # A user on one team puts another team's record id in their own team's URL.
  # Every page must 404 before it reads the record, calls D4H, or calls Mapbox.
  use Web.ConnCase

  import App.DataFixtures

  alias App.Model.EquipmentBrand
  alias App.Model.EquipmentKind
  alias App.Model.EquipmentModel
  alias App.Model.EquipmentPlace
  alias App.Model.EquipmentProblem
  alias App.Model.OutboxMessage
  alias App.Repo

  @templates [
    "/teams/:subdomain/activities/:id",
    "/teams/:subdomain/activities/:id/edit",
    "/teams/:subdomain/activities/:id/history",
    "/teams/:subdomain/activities/:id/travel",
    "/teams/:subdomain/activities/:id/members",
    "/teams/:subdomain/activities/:id/attendance",
    "/teams/:subdomain/activities/:id/take-attendance",
    "/teams/:subdomain/activities/:id/equipment",
    "/teams/:subdomain/activities/:id/fields",
    "/teams/:subdomain/activities/:id/fields/edit",
    "/teams/:subdomain/activities/:id/equipment/add",
    "/teams/:subdomain/activities/:id/templates",
    "/teams/:subdomain/activities/:id/members/add",
    "/teams/:subdomain/activities/:id/members/remove",
    "/teams/:subdomain/activities/:id/members/ask",
    "/teams/:subdomain/activities/:id/members/update",
    "/teams/:subdomain/activities/:id/tags",
    # Files (#1184): this team has them on, so the 404 is the scoping's.
    "/teams/:subdomain/activities/:id/files",
    "/teams/:subdomain/activities/:id/files/:file_id",
    "/teams/:subdomain/activities/:id/files/:file_id/file",
    # An organization's form on an activity (#950): the activity is found through the
    # team first. Web.ActivityOrgFormLiveTest covers a form that's off.
    "/teams/:subdomain/activities/:id/forms",
    "/teams/:subdomain/activities/:id/forms/:form_id",
    "/teams/:subdomain/activities/:id/forms/:form_id/pdf",
    "/teams/:subdomain/activities/:id/forms/:form_id/publish",
    "/teams/:subdomain/activities/:id/forms/:form_id/sign",
    # A team's own form (#1083), with team forms on here, so the 404 is the scoping's.
    "/teams/:subdomain/settings/forms/:id",
    "/teams/:subdomain/settings/forms/:id/edit",
    "/teams/:subdomain/settings/forms/:id/page",
    "/teams/:subdomain/settings/forms/:id/try",
    "/teams/:subdomain/equipment/:id",
    "/teams/:subdomain/equipment/:id/fields",
    "/teams/:subdomain/equipment/:id/fields/edit",
    "/teams/:subdomain/equipment/:id/files",
    "/teams/:subdomain/equipment/:id/files/:file_id",
    "/teams/:subdomain/equipment/:id/files/:file_id/file",
    "/teams/:subdomain/equipment/:id/edit",
    # Checklists (#407): this team has them on, so the 404 is the scoping's.
    "/teams/:subdomain/equipment/:id/checks",
    "/teams/:subdomain/equipment/:id/checks/new",
    "/teams/:subdomain/equipment/:id/checks/:check_id",
    "/teams/:subdomain/equipment/:id/problems/:problem_id/photo",
    "/teams/:subdomain/equipment/:id/sticker/pdf",
    "/teams/:subdomain/equipment/labels/:id/pdf",
    # An equipment batch (#1224) is found through the team first. This team has them on.
    # Web.EquipmentBatchAccessTest covers the batch's own pages and another batch's ids.
    "/teams/:subdomain/equipment/batches/:batch_id/items/:id",
    "/teams/:subdomain/equipment/batches/:batch_id/items/:id/edit",
    "/teams/:subdomain/equipment/batches/:batch_id/existing/:id",
    "/teams/:subdomain/equipment/batches/:batch_id/photos/:id",
    "/teams/:subdomain/checks/:id",
    "/teams/:subdomain/checks/:id/edit",
    "/teams/:subdomain/equipment/:id/history",
    "/teams/:subdomain/equipment/:id/retire",
    "/teams/:subdomain/equipment/brands/:id",
    "/teams/:subdomain/equipment/brands/:id/edit",
    "/teams/:subdomain/equipment/models/:id",
    "/teams/:subdomain/equipment/models/:id/edit",
    "/teams/:subdomain/equipment/models/:id/files",
    "/teams/:subdomain/equipment/models/:id/files/:file_id",
    "/teams/:subdomain/equipment/models/:id/files/:file_id/file",
    "/teams/:subdomain/equipment/places/:id",
    "/teams/:subdomain/equipment/places/:id/edit",
    "/teams/:subdomain/equipment/categories/:id",
    "/teams/:subdomain/equipment/categories/:id/edit",
    "/teams/:subdomain/templates/:id",
    "/teams/:subdomain/templates/:id/edit",
    "/teams/:subdomain/templates/:id/items/edit",
    "/teams/:subdomain/templates/:id/tags/edit",
    "/teams/:subdomain/templates/:id/groups/edit",
    "/teams/:subdomain/templates/:id/fields/edit",
    # Chore pages need member logins, which this team lacks. Web.ChoreLiveTest,
    # Web.ChoreCollectionLiveTest, and Web.Settings.ChoreCategoryLiveTest cover another team's
    # records with them on.
    "/teams/:subdomain/settings/chore-categories/:id",
    "/teams/:subdomain/settings/fields/:id",
    "/teams/:subdomain/settings/fields/:id/edit",
    "/teams/:subdomain/chores/:id",
    "/teams/:subdomain/chores/:id/edit",
    "/teams/:subdomain/whiteboard/:id/edit",
    # Safety reports (#841): this team has them on, so the 404 is the scoping's.
    "/teams/:subdomain/safety-reports/:id",
    "/teams/:subdomain/safety-reports/:id/edit",
    "/teams/:subdomain/safety-reports/:id/documents/:document_id",
    "/teams/:subdomain/safety-reports/:id/files/:file_id",
    # Places change here only on a SAR Duty Records team, which this team isn't.
    # Web.Settings.PlaceLiveTest covers another Records team's place.
    "/teams/:subdomain/settings/places/:id",
    # Certificates (#493): this team has them on, so these find the record through it.
    "/teams/:subdomain/certificates/:id",
    "/teams/:subdomain/certificates/:id/file",
    # A member's own certificate. Web.CertificateFormLiveTest covers another member's.
    "/teams/:subdomain/certificates/:id/edit",
    # A photo a member added that waits (#1029): this team has Member photos on, so it
    # finds the member through it.
    "/teams/:subdomain/members/:id/photo/waiting",
    "/teams/:subdomain/endorsements/:id",
    "/teams/:subdomain/members/:id",
    "/teams/:subdomain/members/:id/edit",
    "/teams/:subdomain/members/:id/photo",
    "/teams/:subdomain/members/:id/groups",
    "/teams/:subdomain/members/:id/chores",
    "/teams/:subdomain/members/:id/equipment",
    "/teams/:subdomain/members/:id/qualifications",
    "/teams/:subdomain/members/:id/card",
    "/teams/:subdomain/members/:id/history",
    "/teams/:subdomain/members/:id/fields",
    "/teams/:subdomain/members/:id/fields/edit",
    "/teams/:subdomain/members/:id/standing",
    "/teams/:subdomain/members/:id/standing/away/new",
    "/teams/:subdomain/members/:id/standing/check-ins/new",
    "/teams/:subdomain/members/:id/image",
    "/teams/:subdomain/members/:id/image/original",
    "/teams/:subdomain/members/:id/certificates/:award_id",
    # View as member (#425), a POST.
    "/teams/:subdomain/members/:id/view-as",
    "/teams/:subdomain/groups/:id",
    "/teams/:subdomain/groups/:id/edit",
    "/teams/:subdomain/groups/:id/review",
    "/teams/:subdomain/groups/:id/rules/:rule_id",
    "/teams/:subdomain/qualifications/:id",
    "/teams/:subdomain/qualifications/:id/edit",
    # A member's letter for a year (#970): the member is found through the team.
    "/teams/:subdomain/tax-credit-letters/:year/members/:id",
    "/teams/:subdomain/tax-credit-letters/:year/members/:id/draft.png",
    "/teams/:subdomain/pdfs/:id",
    "/teams/:subdomain/pdfs/:id/preview.png",
    # A member's own letter (#156). Web.MeLiveTest covers another member on the same team.
    "/teams/:subdomain/me/tax-credit-letters/:id/pdf",
    "/teams/:subdomain/me/qualifications/:id/certificate",
    # Add to calendar (#406). Web.ActivityLiveTest covers an incident a member can't see.
    "/teams/:subdomain/activities/:id/calendar",
    # A team's own report (#768). A built-in one's id is its slug, the same on every team.
    "/teams/:subdomain/reports/:id",
    "/teams/:subdomain/reports/:id/edit",
    "/teams/:subdomain/reports/:id/history",
    "/teams/:subdomain/reports/:id/csv",
    # Only a demo team has an Outbox, and this team isn't one. Web.DemoFlowTest covers
    # another demo's message.
    "/teams/:subdomain/outbox/:id",
    "/teams/:subdomain/outbox/:id/attachments/:attachment_id"
  ]

  setup %{conn: conn} do
    %{user: user, team: team} = user_with_team_fixture()

    team =
      team
      |> Ecto.Changeset.change(
        member_logins: true,
        certificates_enabled: true,
        forms_enabled: true,
        chores_enabled: true,
        member_photos_enabled: true,
        safety_reports_enabled: true,
        files_enabled: true,
        checklists_enabled: true,
        equipment_batches_enabled: true
      )
      |> Repo.update!()

    other_team = team_fixture()
    member = member_fixture(other_team)
    group = group_fixture(other_team)
    endorsement = endorsement_fixture(other_team)

    organization = organization_fixture([other_team])
    activity = activity_fixture(other_team, %{activity_kind: "incident"})
    item = equipment_item_fixture(other_team)
    checklist = checklist_fixture(other_team, %{covers: :items, items: [item]})

    model =
      Repo.insert!(%EquipmentModel{team_id: other_team.id, d4h_model_id: 1, title: "Theirs"})

    other = %{
      activity: activity,
      record_file: record_file_fixture(activity),
      form: form_fixture(organization, %{state: :on}),
      team_form: form_fixture(other_team, %{name: "Debrief", state: :on}),
      member: member,
      group: group,
      rule: group_rule_fixture(group, endorsement),
      qualification: qualification_fixture(other_team),
      item: item,
      item_file: record_file_fixture(item),
      checklist: checklist,
      check: check_fixture(item, checklist, member),
      brand:
        Repo.insert!(%EquipmentBrand{team_id: other_team.id, d4h_brand_id: 1, title: "Theirs"}),
      model: model,
      model_file: record_file_fixture(model),
      item_place:
        Repo.insert!(%EquipmentPlace{team_id: other_team.id, d4h_location_id: 1, title: "Theirs"}),
      kind: Repo.insert!(%EquipmentKind{team_id: other_team.id, d4h_kind_id: 1, title: "Theirs"}),
      label_run:
        Repo.insert!(%App.Model.EquipmentLabelRun{
          team_id: other_team.id,
          prefix: "TH-",
          first_number: "101"
        }),
      template: template_fixture(other_team),
      chore_category: chore_category_fixture(other_team),
      field: custom_field_fixture(other_team),
      chore: chore_fixture(member, chore_category_fixture(other_team)),
      endorsement: endorsement,
      whiteboard_note: whiteboard_note_fixture(other_team),
      safety_report: safety_report_fixture(other_team),
      place: location_bookmark_fixture(other_team),
      letter: tax_credit_letter_fixture(member),
      award: certificate_award_fixture(other_team, member),
      outbox: OutboxMessage.add_text!("+16045551234", "Theirs"),
      certificate: certificate_fixture(member, qualification_fixture(other_team)),
      waiting_photo: member_photo_fixture(member),
      report:
        Repo.insert!(%App.Model.SavedReport{
          team_id: other_team.id,
          name: "Theirs",
          query: "select title from groups"
        })
    }

    other =
      Map.put(
        other,
        :problem,
        Repo.insert!(%EquipmentProblem{
          team_id: other_team.id,
          equipment_item_id: item.id,
          check_id: other.check.id,
          line_text: "Not in D4H: Theirs",
          line_key: "theirs",
          note: "",
          found_title: "Theirs",
          photo_token: "theirs"
        })
      )

    other = Map.merge(other, batch_records(other_team, user))

    %{conn: log_in_user(conn, user), team: team, other: other}
  end

  # A batch on the other team, with an item and its photo. This team's own admin started
  # it, so only the team in the address can be what refuses it.
  defp batch_records(team, user) do
    ids = %{team_id: team.id, user_id: user.id}

    batch =
      App.Model.EquipmentBatch
      |> struct!(Map.merge(ids, %{name: "Theirs", start_kind: :new_place, start_title: "Theirs"}))
      |> Repo.insert!()

    ids = Map.put(ids, :equipment_batch_id, batch.id)

    draft =
      App.Model.EquipmentBatchItem
      |> struct!(Map.merge(ids, %{title: "Theirs", run: "theirs"}))
      |> Repo.insert!()

    photo =
      struct!(
        App.Model.EquipmentBatchPhoto,
        Map.merge(ids, %{
          equipment_batch_item_id: draft.id,
          file_token: "theirs",
          position: 1,
          state: :ready
        })
      )

    %{batch: batch, batch_photo: Repo.insert!(photo)}
  end

  test "every team route with an id is covered here" do
    routed =
      Web.Router.__routes__()
      |> Enum.map(& &1.path)
      |> Enum.filter(&(String.starts_with?(&1, "/teams/:subdomain/") and &1 =~ "/:id"))
      |> MapSet.new()

    assert MapSet.new(@templates) == routed
  end

  for template <- @templates do
    test "#{template} 404s for another team's record", %{conn: conn, team: team, other: other} do
      path = path_for(unquote(template), team.subdomain, other)

      assert_error_sent 404, fn -> request(conn, unquote(template), path) end
    end
  end

  defp request(conn, "/teams/:subdomain/members/:id/view-as", path), do: post(conn, path)

  defp request(conn, "/teams/:subdomain/activities/:id/forms/:form_id/pdf", path),
    do: post(conn, path)

  defp request(conn, _template, path), do: get(conn, path)

  describe "a member who is not a team admin" do
    # Public routes under /teams/:subdomain, outside the team pages.
    @public ["/teams/:subdomain/logo"]

    setup %{conn: conn} do
      %{team: team, user: user} = member_with_login_fixture()
      %{conn: log_in_user(conn, user), member_team: team}
    end

    test "gets a 404 from every team route not listed in Web.RouterTest", %{
      conn: conn,
      member_team: team
    } do
      templates =
        for %{verb: :get, path: "/teams/:subdomain" <> _rest = path} <- Web.Router.__routes__(),
            path not in @public,
            path not in Web.RouterTest.member_route_paths(),
            uniq: true,
            do: path

      assert length(templates) > 40

      for template <- templates do
        path = template |> String.replace(":subdomain", team.subdomain) |> fill_ids()
        assert_error_sent 404, fn -> get(conn, path) end
      end
    end
  end

  # Any id: the team hook refuses before the page reads one.
  defp fill_ids(path), do: Regex.replace(~r/:[a-z_]+/, path, "1")

  defp path_for("/teams/:subdomain/members/:id/certificates/:award_id", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/certificates/#{o.award.id}"

  defp path_for("/teams/:subdomain/me/qualifications/:id/certificate", s, o),
    do: ~p"/teams/#{s}/me/qualifications/#{o.award.id}/certificate"

  defp path_for("/teams/:subdomain/members/:id/view-as", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/view-as"

  defp path_for("/teams/:subdomain/members/:id/edit", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/edit"

  defp path_for("/teams/:subdomain/members/:id/photo", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/photo"

  defp path_for("/teams/:subdomain/groups/:id/rules/:rule_id", s, o),
    do: ~p"/teams/#{s}/groups/#{o.group.id}/rules/#{o.rule.id}"

  defp path_for("/teams/:subdomain/groups/:id/edit", s, o),
    do: ~p"/teams/#{s}/groups/#{o.group.id}/edit"

  defp path_for("/teams/:subdomain/qualifications/:id/edit", s, o),
    do: ~p"/teams/#{s}/qualifications/#{o.qualification.id}/edit"

  defp path_for("/teams/:subdomain/activities/:id", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}"

  defp path_for("/teams/:subdomain/activities/:id/forms", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/forms"

  defp path_for("/teams/:subdomain/activities/:id/forms/:form_id", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/forms/#{o.form.id}"

  defp path_for("/teams/:subdomain/activities/:id/forms/:form_id/publish", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/forms/#{o.form.id}/publish"

  defp path_for("/teams/:subdomain/activities/:id/forms/:form_id/sign", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/forms/#{o.form.id}/sign"

  defp path_for("/teams/:subdomain/activities/:id/forms/:form_id/pdf", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/forms/#{o.form.id}/pdf"

  defp path_for("/teams/:subdomain/activities/:id/files", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/files"

  defp path_for("/teams/:subdomain/activities/:id/files/:file_id", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/files/#{o.record_file.id}"

  defp path_for("/teams/:subdomain/activities/:id/files/:file_id/file", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/files/#{o.record_file.id}/file"

  defp path_for("/teams/:subdomain/activities/:id/edit", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/edit"

  defp path_for("/teams/:subdomain/activities/:id/history", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/history"

  defp path_for("/teams/:subdomain/activities/:id/members", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/members"

  defp path_for("/teams/:subdomain/activities/:id/travel", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/travel"

  defp path_for("/teams/:subdomain/activities/:id/attendance", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/attendance"

  defp path_for("/teams/:subdomain/activities/:id/take-attendance", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/take-attendance"

  defp path_for("/teams/:subdomain/activities/:id/equipment", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/equipment"

  defp path_for("/teams/:subdomain/activities/:id/fields", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/fields"

  defp path_for("/teams/:subdomain/activities/:id/fields/edit", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/fields/edit"

  defp path_for("/teams/:subdomain/activities/:id/equipment/add", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/equipment/add"

  defp path_for("/teams/:subdomain/activities/:id/templates", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/templates"

  defp path_for("/teams/:subdomain/activities/:id/members/add", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/members/add"

  defp path_for("/teams/:subdomain/activities/:id/members/remove", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/members/remove"

  defp path_for("/teams/:subdomain/activities/:id/members/ask", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/members/ask"

  defp path_for("/teams/:subdomain/activities/:id/members/update", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/members/update"

  defp path_for("/teams/:subdomain/activities/:id/tags", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/tags"

  defp path_for("/teams/:subdomain/equipment/:id", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}"

  defp path_for("/teams/:subdomain/equipment/:id/checks", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/checks"

  defp path_for("/teams/:subdomain/equipment/:id/checks/new", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/checks/new"

  defp path_for("/teams/:subdomain/equipment/:id/checks/:check_id", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/checks/#{o.check.id}"

  defp path_for("/teams/:subdomain/equipment/:id/problems/:problem_id/photo", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/problems/#{o.problem.id}/photo"

  defp path_for("/teams/:subdomain/equipment/:id/sticker/pdf", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/sticker/pdf"

  defp path_for("/teams/:subdomain/equipment/labels/:id/pdf", s, o),
    do: ~p"/teams/#{s}/equipment/labels/#{o.label_run.id}/pdf"

  defp path_for("/teams/:subdomain/checks/:id", s, o),
    do: ~p"/teams/#{s}/checks/#{o.checklist.id}"

  defp path_for("/teams/:subdomain/checks/:id/edit", s, o),
    do: ~p"/teams/#{s}/checks/#{o.checklist.id}/edit"

  defp path_for("/teams/:subdomain/equipment/batches/:batch_id/existing/:id", s, o),
    do: ~p"/teams/#{s}/equipment/batches/#{o.batch.id}/existing/#{o.item.id}"

  defp path_for("/teams/:subdomain/equipment/batches/:batch_id/photos/:id", s, o),
    do: ~p"/teams/#{s}/equipment/batches/#{o.batch.id}/photos/#{o.batch_photo.id}"

  defp path_for("/teams/:subdomain/equipment/batches/:batch_id/items/:id" <> rest, s, o),
    do:
      "/teams/#{s}/equipment/batches/#{o.batch.id}/items/#{o.batch_photo.equipment_batch_item_id}#{rest}"

  defp path_for("/teams/:subdomain/equipment/:id/files", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/files"

  defp path_for("/teams/:subdomain/equipment/:id/files/:file_id", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/files/#{o.item_file.id}"

  defp path_for("/teams/:subdomain/equipment/:id/files/:file_id/file", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/files/#{o.item_file.id}/file"

  defp path_for("/teams/:subdomain/equipment/:id/fields", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/fields"

  defp path_for("/teams/:subdomain/equipment/:id/fields/edit", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/fields/edit"

  defp path_for("/teams/:subdomain/equipment/:id/edit", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/edit"

  defp path_for("/teams/:subdomain/equipment/:id/history", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/history"

  defp path_for("/teams/:subdomain/equipment/:id/retire", s, o),
    do: ~p"/teams/#{s}/equipment/#{o.item.id}/retire"

  defp path_for("/teams/:subdomain/equipment/brands/:id" <> rest, s, o),
    do: "/teams/#{s}/equipment/brands/#{o.brand.id}#{rest}"

  defp path_for("/teams/:subdomain/equipment/models/:id/files/:file_id" <> rest, s, o),
    do: "/teams/#{s}/equipment/models/#{o.model.id}/files/#{o.model_file.id}#{rest}"

  defp path_for("/teams/:subdomain/equipment/models/:id" <> rest, s, o),
    do: "/teams/#{s}/equipment/models/#{o.model.id}#{rest}"

  defp path_for("/teams/:subdomain/equipment/places/:id" <> rest, s, o),
    do: "/teams/#{s}/equipment/places/#{o.item_place.id}#{rest}"

  defp path_for("/teams/:subdomain/equipment/categories/:id" <> rest, s, o),
    do: "/teams/#{s}/equipment/categories/#{o.kind.id}#{rest}"

  defp path_for("/teams/:subdomain/endorsements/:id", s, o),
    do: ~p"/teams/#{s}/endorsements/#{o.endorsement.id}"

  defp path_for("/teams/:subdomain/templates/:id", s, o),
    do: ~p"/teams/#{s}/templates/#{o.template.id}"

  defp path_for("/teams/:subdomain/templates/:id/edit", s, o),
    do: ~p"/teams/#{s}/templates/#{o.template.id}/edit"

  defp path_for("/teams/:subdomain/templates/:id/items/edit", s, o),
    do: ~p"/teams/#{s}/templates/#{o.template.id}/items/edit"

  defp path_for("/teams/:subdomain/templates/:id/tags/edit", s, o),
    do: ~p"/teams/#{s}/templates/#{o.template.id}/tags/edit"

  defp path_for("/teams/:subdomain/templates/:id/groups/edit", s, o),
    do: ~p"/teams/#{s}/templates/#{o.template.id}/groups/edit"

  defp path_for("/teams/:subdomain/templates/:id/fields/edit", s, o),
    do: ~p"/teams/#{s}/templates/#{o.template.id}/fields/edit"

  defp path_for("/teams/:subdomain/settings/chore-categories/:id", s, o),
    do: ~p"/teams/#{s}/settings/chore-categories/#{o.chore_category.id}"

  defp path_for("/teams/:subdomain/settings/fields/:id", s, o),
    do: ~p"/teams/#{s}/settings/fields/#{o.field.id}"

  defp path_for("/teams/:subdomain/settings/fields/:id/edit", s, o),
    do: ~p"/teams/#{s}/settings/fields/#{o.field.id}/edit"

  defp path_for("/teams/:subdomain/settings/places/:id", s, o),
    do: ~p"/teams/#{s}/settings/places/#{o.place.id}"

  defp path_for("/teams/:subdomain/chores/:id", s, o), do: ~p"/teams/#{s}/chores/#{o.chore.id}"

  defp path_for("/teams/:subdomain/chores/:id/edit", s, o),
    do: ~p"/teams/#{s}/chores/#{o.chore.id}/edit"

  defp path_for("/teams/:subdomain/certificates/:id", s, o),
    do: ~p"/teams/#{s}/certificates/#{o.certificate.id}"

  defp path_for("/teams/:subdomain/certificates/:id/file", s, o),
    do: ~p"/teams/#{s}/certificates/#{o.certificate.id}/file"

  defp path_for("/teams/:subdomain/certificates/:id/edit", s, o),
    do: ~p"/teams/#{s}/certificates/#{o.certificate.id}/edit"

  defp path_for("/teams/:subdomain/members/:id/photo/waiting", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/photo/waiting"

  defp path_for("/teams/:subdomain/members/:id", s, o), do: ~p"/teams/#{s}/members/#{o.member.id}"

  defp path_for("/teams/:subdomain/members/:id/groups", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/groups"

  defp path_for("/teams/:subdomain/members/:id/chores", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/chores"

  defp path_for("/teams/:subdomain/members/:id/equipment", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/equipment"

  defp path_for("/teams/:subdomain/members/:id/qualifications", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/qualifications"

  defp path_for("/teams/:subdomain/members/:id/card", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/card"

  defp path_for("/teams/:subdomain/members/:id/history", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/history"

  defp path_for("/teams/:subdomain/members/:id/fields", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/fields"

  defp path_for("/teams/:subdomain/members/:id/fields/edit", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/fields/edit"

  defp path_for("/teams/:subdomain/members/:id/standing", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/standing"

  defp path_for("/teams/:subdomain/members/:id/standing/away/new", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/standing/away/new"

  defp path_for("/teams/:subdomain/members/:id/standing/check-ins/new", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/standing/check-ins/new"

  defp path_for("/teams/:subdomain/members/:id/image", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/image"

  defp path_for("/teams/:subdomain/members/:id/image/original", s, o),
    do: ~p"/teams/#{s}/members/#{o.member.id}/image/original"

  defp path_for("/teams/:subdomain/groups/:id", s, o), do: ~p"/teams/#{s}/groups/#{o.group.id}"

  defp path_for("/teams/:subdomain/groups/:id/review", s, o),
    do: ~p"/teams/#{s}/groups/#{o.group.id}/review"

  defp path_for("/teams/:subdomain/qualifications/:id", s, o),
    do: ~p"/teams/#{s}/qualifications/#{o.qualification.id}"

  defp path_for("/teams/:subdomain/tax-credit-letters/:year/members/:id" <> rest, s, o),
    do: "/teams/#{s}/tax-credit-letters/#{o.letter.year}/members/#{o.member.id}#{rest}"

  defp path_for("/teams/:subdomain/activities/:id/calendar", s, o),
    do: ~p"/teams/#{s}/activities/#{o.activity.id}/calendar"

  defp path_for("/teams/:subdomain/me/tax-credit-letters/:id/pdf", s, o),
    do: ~p"/teams/#{s}/me/tax-credit-letters/#{o.letter.id}/pdf"

  defp path_for("/teams/:subdomain/pdfs/:id", s, o),
    do: ~p"/teams/#{s}/pdfs/#{o.letter.id}"

  defp path_for("/teams/:subdomain/pdfs/:id/preview.png", s, o),
    do: ~p"/teams/#{s}/pdfs/#{o.letter.id}/preview.png"

  defp path_for("/teams/:subdomain/whiteboard/:id/edit", s, o),
    do: ~p"/teams/#{s}/whiteboard/#{o.whiteboard_note.id}/edit"

  defp path_for("/teams/:subdomain/safety-reports/:id", s, o),
    do: ~p"/teams/#{s}/safety-reports/#{o.safety_report.id}"

  defp path_for("/teams/:subdomain/safety-reports/:id/edit", s, o),
    do: ~p"/teams/#{s}/safety-reports/#{o.safety_report.id}/edit"

  defp path_for("/teams/:subdomain/safety-reports/:id/documents/:document_id", s, o),
    do: ~p"/teams/#{s}/safety-reports/#{o.safety_report.id}/documents/1"

  defp path_for("/teams/:subdomain/safety-reports/:id/files/:file_id", s, o),
    do: ~p"/teams/#{s}/safety-reports/#{o.safety_report.id}/files/1"

  defp path_for("/teams/:subdomain/outbox/:id/attachments/:attachment_id", s, o),
    do: "/teams/#{s}/outbox/#{o.outbox.id}/attachments/1"

  defp path_for("/teams/:subdomain/outbox/:id" <> rest, s, o),
    do: "/teams/#{s}/outbox/#{o.outbox.id}#{rest}"

  defp path_for("/teams/:subdomain/settings/forms/:id" <> rest, s, o),
    do: "/teams/#{s}/settings/forms/#{o.team_form.id}#{rest}"

  defp path_for("/teams/:subdomain/reports/:id" <> rest, s, o),
    do: "/teams/#{s}/reports/#{o.report.id}#{rest}"
end
