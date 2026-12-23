defmodule Web.DeleteConfirm do
  @moduledoc """
  The confirm dialog a record's Delete action opens, as `data-confirm` attributes for
  `/styles/confirm-dialog`. A delete has no page of its own (docs/urls.md): the dialog
  says what goes with it, and one that takes members' work asks for the box ticked (#651).
  """

  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.AttendanceScan
  alias App.Model.GroupRule
  alias App.Model.MemberQualificationAward
  alias App.Model.SavedReport
  alias App.Model.Template
  alias App.Repo
  alias Service.Format
  alias Web.Components.Messages

  @doc """
  An activity with attendance, or scans not sent, asks for the box ticked. Sign-ups are
  counted too, since deleting emails nobody.
  """
  def activity(team, activity, now) do
    signed_up = Attendance.signed_up_count(activity, now)
    attended = Attendance.attended_count(activity, now)
    not_sent = activity |> AttendanceScan.not_sent_kinds() |> length()

    items =
      Enum.reject(
        [
          signed_up > 0 && "#{members(signed_up)} signed up. SAR Duty does not tell them.",
          attended > 0 && attended_text(activity, attended),
          not_sent > 0 && "Attendance recorded for #{members(not_sent)} is not sent yet.",
          "It leaves every list and letter. Take attendance stops taking scans for it."
        ],
        &(!&1)
      )

    case activity_lost(attended, not_sent) do
      nil ->
        simple("Delete #{activity.title}? #{Enum.join(items, " ")}", "Delete activity")

      lost ->
        ticked(team, "Delete the activity #{activity.title}?", "Delete activity",
          items: items,
          lost: lost
        )
    end
  end

  # Until a first send or publishing, the rows are sign-ups and anyone marked by hand, and
  # nothing tells them apart.
  defp attended_text(activity, attended) do
    if activity.attendance_sent_at == nil and not Activity.locked?(activity),
      do: "#{members(attended)} signed up or attended. SAR Duty does not tell them.",
      else: "Its attendance for #{members(attended)} stops counting."
  end

  defp activity_lost(0, 0), do: nil
  defp activity_lost(attended, 0), do: "the attendance for #{members(attended)} is lost"

  defp activity_lost(0, not_sent),
    do: "the attendance not sent for #{members(not_sent)} is lost"

  defp activity_lost(attended, not_sent),
    do: "#{activity_lost(attended, 0)}, and so is what is not sent for #{members(not_sent)}"

  defp members(count), do: Format.count(count, one: "%d member", many: "%d members")

  @doc "An item's own files go with it (#1184 R46), not its model's, and its checks (#1241)."
  def item(item, files \\ 0, checks \\ 0) do
    counts =
      for {n, one, many} <- [{files, "file", "files"}, {checks, "check", "checks"}],
          n > 0,
          do: Format.count(n, one: "%d #{one}", many: "%d #{many}")

    gone =
      case counts do
        [] -> "."
        counts -> ", and its #{Format.and_list(counts)} #{verb(files + checks)} deleted."
      end

    simple(
      "Delete #{item.title}? Its activities lose it too#{gone} To keep its history, retire it instead.",
      "Delete item"
    )
  end

  defp verb(1), do: "is"
  defp verb(_count), do: "are"

  @doc "A brand no item has takes its unused models with it (#1149)."
  def brand(brand), do: simple("Delete #{brand.title}? Its unused models go too.", "Delete brand")

  def model(model, files \\ 0)
  def model(model, 0), do: simple("Delete #{model.title}?", "Delete model")

  def model(model, files) do
    files = Service.Format.count(files, one: "Its %d file is", many: "Its %d files are")
    simple("Delete #{model.title}? #{files} deleted too.", "Delete model")
  end

  def place(place), do: simple("Delete #{place.title}?", "Delete place")
  def category(kind), do: simple("Delete #{kind.title}?", "Delete category")

  @doc "A qualification takes its awards with it."
  def qualification(team, qualification) do
    case MemberQualificationAward.holder_count(qualification) do
      0 ->
        simple("Delete #{qualification.title}? Nobody holds it.", "Delete qualification")

      count ->
        holders = Format.count(count, one: "%d member loses", many: "%d members lose")

        ticked(team, "Delete the qualification #{qualification.title}?", "Delete qualification",
          items: ["#{holders} it."],
          lost: "#{holders} it"
        )
    end
  end

  @doc """
  A custom field nobody has answered (#1056). One with answers is archived instead, so
  this one takes nothing with it but the field, which D4H can't bring back.
  """
  def field(team, field) do
    answers = Web.FieldText.answers(field.target, 0)

    "Delete the #{field.title} field? #{answers}"
    |> simple("Delete field")
    |> Map.put("data-confirm-warning", "#{D4H.service_name(team)} can't bring it back.")
  end

  @doc "A file (#1184): its row and its stored files go, and nothing brings them back."
  def file(file, model_items \\ nil)

  def file(file, nil), do: file(file, {nil, 0})

  def file(file, {_model, 0}),
    do: simple("Delete #{file.name}? It is gone for good.", "Delete file")

  # A model's file shows on every item of the model (#1184 R41).
  def file(file, {model, items}) do
    lose =
      Service.Format.count(items,
        one: "The %d #{model} item loses it.",
        many: "All %d #{model} items lose it."
      )

    simple("Delete #{file.name}? #{lose} It is gone for good.", "Delete file")
  end

  @doc "A Files tab's checked files: /styles/confirm-dialog#many."
  def files(files, model \\ nil) do
    count = length(files)
    counted = Format.count(count, one: "%d file", many: "%d files")
    who = files |> Enum.map(& &1.name) |> Messages.names_or_count(counted)
    gone = if count == 1, do: "It is gone for good.", else: "They are gone for good."

    "Delete #{who}? #{gone}"
    |> simple(Format.count(count, one: "Delete %d file", many: "Delete %d files"))
    |> put_model_files(files, model)
    |> Map.merge(Messages.confirm_check(count, "I understand #{counted} are gone for good."))
  end

  defp put_model_files(attrs, _files, nil), do: attrs

  defp put_model_files(attrs, files, model) do
    case Enum.count(files, & &1.equipment_model_id) do
      0 ->
        attrs

      shared ->
        lose =
          cond do
            shared < length(files) -> Format.count(shared, one: "%d of them", many: "%d of them")
            shared == 1 -> "it"
            true -> "them"
          end

        Map.put(attrs, "data-confirm-warning", "Every #{model} item loses #{lose}.")
    end
  end

  @doc "A form no PDF was published from (App.Operation.DeleteForm), so only it goes."
  def form(form) do
    simple(
      "Delete #{form.name}? No PDF was published from it, so nothing else goes. Answers on activities stay.",
      "Delete form"
    )
  end

  @doc "A template is SAR Duty's own, so deleting it changes nothing in D4H."
  def template(template) do
    simple(
      "Delete the #{template.title} template? Its items stay, and so do the activities it went on.",
      "Delete template"
    )
  end

  @doc "A saved report is only its query: the records it reads stay."
  def report(report) do
    simple(
      "Delete the #{report.name} report? It stays under Recently deleted on Reports for #{Format.days(SavedReport.deleted_days())}, then goes for good.",
      "Delete report"
    )
  end

  @doc """
  A group takes its members and rules with it, and stops what names it: other groups'
  rules, templates that add its members, and the attendance check. `context` is
  `BuildGroupRulePreview.load/1`'s, and `templates` is `template_titles/2`'s.
  """
  def group(team, group, member_count, context, templates) do
    own_rules = Map.get(context.rules, group.d4h_group_id, [])
    leave = Format.count(member_count, one: "%d member leaves", many: "%d members leave")

    items =
      Enum.reject(
        [
          if(member_count == 0, do: "Nobody is in it.", else: "Its #{leave} it."),
          if(own_rules != [],
            do:
              "Its #{Format.count(length(own_rules), one: "rule is", many: "%d rules are")} deleted."
          ),
          rules_text(naming_groups(context, group)),
          templates_text(templates),
          if(team.watch_d4h_group_id == group.d4h_group_id,
            do: "The attendance check stops until you select another group."
          )
        ],
        &is_nil/1
      )

    case group_lost(member_count, own_rules, leave) do
      nil ->
        simple("Delete #{group.title}? #{Enum.join(items, " ")}", "Delete group")

      lost ->
        ticked(team, "Delete the group #{group.title}?", "Delete group", items: items, lost: lost)
    end
  end

  @doc "The titles of the templates that add a group's members, A to Z."
  def template_titles(team, group) do
    Template
    |> join(:inner, [t], tg in assoc(t, :template_groups))
    |> where([t, tg], t.team_id == ^team.id and tg.group_id == ^group.id)
    |> order_by([t], asc: t.title)
    |> select([t], t.title)
    |> Repo.all()
  end

  # Red, though the Actions link isn't a red button.
  defp simple(message, button),
    do: %{
      "data-confirm" => message,
      "data-confirm-button" => button,
      "data-confirm-danger" => true
    }

  defp ticked(team, message, button, items: items, lost: lost),
    do: %{
      "data-confirm" => message,
      "data-confirm-list" => Jason.encode!(items),
      "data-confirm-warning" => "#{D4H.service_name(team)} can't bring it back.",
      "data-confirm-check" => "I understand #{lost}.",
      "data-confirm-button" => button,
      "data-confirm-danger" => true
    }

  defp group_lost(0, _own_rules, _leave), do: nil
  defp group_lost(_count, [], leave), do: "#{leave} it"

  defp group_lost(count, _own_rules, _leave),
    do: "#{Format.count(count, one: "%d member", many: "%d members")} and its rules are lost"

  defp naming_groups(context, group) do
    context.rules
    |> GroupRule.used_by(group.d4h_group_id)
    |> Enum.map(&context.groups[&1])
    |> Enum.reject(&is_nil/1)
    |> Enum.map(& &1.title)
    |> Enum.sort()
  end

  defp rules_text([]), do: nil

  defp rules_text(groups),
    do: "The rules of #{Format.and_list(groups)} stop working until you change them."

  defp templates_text([]), do: nil
  defp templates_text([one]), do: "The template #{one} stops adding its members."

  defp templates_text(templates),
    do: "The templates #{Format.and_list(templates)} stop adding its members."
end
