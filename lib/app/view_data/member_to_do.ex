defmodule App.ViewData.MemberToDo do
  @moduledoc """
  "For you to do" on the Dashboard (#389, #406): each item stays until it's done. Pure:
  what SAR Duty knows about the member in, items out.

  - `:off_call`: while a time entered once has them off call (#1267), until it ends. Not a
    weekly time, a D4H repeat, or an away period: those are no one's to end early.
  - `:sign`: each form a team admin asked them to sign (#993), until they sign or the
    request ends.
  - `:check`: each checklist with items due now for them (#407), one line a checklist,
    until each item is checked: `checklist`, `due` the soonest, and `items`.
  - `:card`: their ID card, until it's in Wallet (`MemberCard.in_wallet?/1`).
  - `:qualification`: each one expiring within 60 days, until it's renewed, or while a
    certificate for it waits (#493).
  - `:declined_chores`: their declined chores (#341), until they delete them.
  - `:declined_certificates`: their declined certificates (#493), until they delete them.
  - `:declined_safety_reports`: their declined safety reports (#841), until they delete
    them.
  - `:add_photo`: with no photo and none waiting (#1028), until they add one. A team
    admin's ask or a decline takes its place.
  - `:photo_ask`: a team admin's ask for a photo (#1030), until a photo is added.
  - `:declined_photo`: the photo they added that a team admin declined (#1029), until
    they add another (`MemberPhoto.declined_for_member/1`). It takes an ask's place.
  - `:travel`: each activity whose travel a team admin set for them (#230), until they
    check it, or that they attended with no travel set, until they set it. Either way
    only until the activity is published.
  """

  alias App.Model.OnCall

  @doc """
  Items in that order. `card` is the member's current card or nil, and `rows` their
  qualifications from `MemberRecords.qualification_rows/2`.
  `extras` may hold `on_call:` their `App.Model.OnCall`, or nil on a team with On call off,
  `chores:` their chores, `certificates:` the certificates they sent and
  haven't deleted, `safety_reports:` their declined safety reports, `trips:` their unchecked trips on open activities, each with its
  activity (`Trip.unchecked_for_member/1`), `unset:` their attended rows with no trip
  (`Trip.unset_for_member/2`), `sign:` their open requests to sign, oldest first,
  each `%{request, asked_by}`: the request with its activity, and who asked's name,
  `photo_ask:` their open ask for a photo as `%{ask, asked_by}`, or nil,
  `declined_photo:` their declined photo or nil, `no_photo?:` whether they have no
  photo and none waiting, and `checks:` the checks due now for them, soonest first, each
  `%{checklist:, item:, due:}` (App.ViewData.CheckDue.due_now_for/3).
  """
  def items(card, in_wallet?, rows, extras \\ []) do
    certificates = Keyword.get(extras, :certificates, [])

    off_call_items(extras[:on_call]) ++
      sign_items(extras[:sign] || []) ++
      check_items(Keyword.get(extras, :checks, [])) ++
      card_items(card, in_wallet?) ++
      qualification_items(rows, certificates) ++
      declined(extras, certificates) ++
      photo_items(extras) ++
      travel_items(Keyword.get(extras, :trips, []), Keyword.get(extras, :unset, []))
  end

  defp off_call_items(nil), do: []

  defp off_call_items(on_call),
    do: if(OnCall.off_once?(on_call), do: [%{key: :off_call, on_call: on_call}], else: [])

  defp sign_items(sign), do: Enum.map(sign, &Map.put(&1, :key, :sign))

  defp check_items(due) do
    due
    |> Enum.group_by(& &1.checklist.id)
    |> Enum.map(fn {_id, entries} -> check_item(entries) end)
    |> Enum.sort_by(&{Date.to_gregorian_days(&1.due), String.downcase(&1.checklist.name)})
  end

  defp check_item([first | _rest] = entries) do
    %{
      key: :check,
      checklist: first.checklist,
      due: entries |> Enum.map(& &1.due) |> Enum.min(Date),
      items: entries |> Enum.map(& &1.item) |> Service.NameSort.by_title()
    }
  end

  # What a team admin declined, for the member to read and delete: chores, certificates,
  # then safety reports.
  defp declined(extras, certificates) do
    declined_items(Keyword.get(extras, :chores, [])) ++
      declined_certificate_items(certificates) ++
      declined_safety_report_items(Keyword.get(extras, :safety_reports, []))
  end

  # One photo item at most. An unanswered decline keeps its message in view, so it stands
  # in for any ask, its own (#1028) or a team admin's after it.
  defp photo_items(extras) do
    declined = Keyword.get(extras, :declined_photo)
    asked = Keyword.get(extras, :photo_ask)

    cond do
      declined -> [%{key: :declined_photo, photo: declined}]
      asked -> [Map.put(asked, :key, :photo_ask)]
      Keyword.get(extras, :no_photo?, false) -> [%{key: :add_photo}]
      true -> []
    end
  end

  # One per activity, oldest first: `trips` a team admin set to check, and `unset` rows
  # with nothing set.
  defp travel_items(trips, unset) do
    trips = Enum.group_by(trips, & &1.activity_id)
    unset = Enum.group_by(unset, & &1.activity_id)

    (Map.values(trips) ++ Map.values(unset))
    |> Enum.map(&hd(&1).activity)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.started_at, DateTime)
    |> Enum.map(fn activity ->
      %{
        key: :travel,
        activity: activity,
        trips: Map.get(trips, activity.id, []),
        unset: Map.get(unset, activity.id, [])
      }
    end)
  end

  defp declined_certificate_items(certificates) do
    case Enum.filter(certificates, &(&1.status == :declined)) do
      [] -> []
      declined -> [%{key: :declined_certificates, certificates: declined}]
    end
  end

  defp declined_safety_report_items(reports) do
    case Enum.filter(reports, &(&1.status == :declined)) do
      [] -> []
      declined -> [%{key: :declined_safety_reports, safety_reports: declined}]
    end
  end

  defp declined_items(chores) do
    case Enum.filter(chores, &(&1.status == :declined)) do
      [] -> []
      declined -> [%{key: :declined_chores, chores: declined}]
    end
  end

  defp card_items(nil, _in_wallet?), do: []
  defp card_items(_card, true), do: []
  defp card_items(card, false), do: [%{key: :card, card: card}]

  defp qualification_items(rows, certificates) do
    waiting =
      for %{status: :waiting} = c <- certificates, into: MapSet.new(), do: c.qualification_id

    for %{status: :expiring, award: award, days_left: days} <- rows,
        not MapSet.member?(waiting, Map.get(award, :qualification_id)) do
      %{key: :qualification, award: award, days: days}
    end
  end
end
