defmodule App.ViewData.MemberToDo do
  @moduledoc """
  "For you to do" on the Dashboard (#389, #406): each item stays until it's done. Pure:
  what SAR Duty knows about the member in, items out.

  - `:sign`: each form a team admin asked them to sign (#993), until they sign or the
    request ends.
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
    they add another (`MemberPhoto.declined_for_member/1`).
  - `:travel`: each activity whose travel a team admin set for them (#230), until they
    check it, or that they attended with no travel set, until they set it. Either way
    only until the activity is published.
  """

  @doc """
  Items in that order. `card` is the member's current card or nil, and `rows` their
  qualifications from `MemberRecords.qualification_rows/2`.
  `extras` may hold `chores:` their chores, `certificates:` the certificates they sent and
  haven't deleted, `safety_reports:` their declined safety reports, `trips:` their unchecked trips on open activities, each with its
  activity (`Trip.unchecked_for_member/1`), `unset:` their attended rows with no trip
  (`Trip.unset_for_member/2`), `sign:` their open requests to sign, oldest first,
  each `%{request, asked_by}`: the request with its activity, and who asked's name,
  `photo_ask:` their open ask for a photo as `%{ask, asked_by}`, or nil,
  `declined_photo:` their declined photo or nil, and `no_photo?:` whether they have no
  photo and none waiting.
  """
  def items(card, in_wallet?, rows, extras \\ []) do
    certificates = Keyword.get(extras, :certificates, [])
    sign = Keyword.get(extras, :sign, [])

    Enum.map(sign, &Map.put(&1, :key, :sign)) ++
      card_items(card, in_wallet?) ++
      qualification_items(rows, certificates) ++
      declined(extras, certificates) ++
      photo_items(extras) ++
      travel_items(Keyword.get(extras, :trips, []), Keyword.get(extras, :unset, []))
  end

  # What a team admin declined, for the member to read and delete: chores, certificates,
  # then safety reports.
  defp declined(extras, certificates) do
    declined_items(Keyword.get(extras, :chores, [])) ++
      declined_certificate_items(certificates) ++
      declined_safety_report_items(Keyword.get(extras, :safety_reports, []))
  end

  # A team admin's ask for a photo, then the photo of theirs that was declined. The ask a
  # decline made (#1028) is the decline itself, so it shows once, as the decline. With
  # neither, a member with no photo adds one unasked.
  defp photo_items(extras) do
    asked = Keyword.get(extras, :photo_ask)
    declined = Keyword.get(extras, :declined_photo)
    asked = if declined && asked && asked.ask.declined, do: nil, else: asked

    case List.wrap(asked && Map.put(asked, :key, :photo_ask)) ++
           List.wrap(declined && %{key: :declined_photo, photo: declined}) do
      [] -> if Keyword.get(extras, :no_photo?, false), do: [%{key: :add_photo}], else: []
      items -> items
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
