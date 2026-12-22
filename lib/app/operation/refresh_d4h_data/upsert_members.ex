defmodule App.Operation.RefreshD4HData.UpsertMembers do
  import Ecto.Query

  alias App.Adapter.D4H
  alias App.Model.Member
  alias App.Operation.AddAwayPeriod
  alias App.Operation.RecordD4HChanges
  alias App.Operation.RefreshD4HData.Progress
  alias App.Operation.RefreshD4HData.StaleRows
  alias App.Repo

  require Logger

  @chunk_size 100

  def call(d4h, team, progress) do
    d4h_members = D4H.fetch_team_members(d4h)
    total_count = Enum.count(d4h_members)

    progress = Progress.update_stage(progress, "Members", total_count)
    now = DateTime.utc_now(:second)

    chunks = Enum.chunk_every(d4h_members, @chunk_size)

    progress =
      Enum.reduce(chunks, progress, fn chunk, progress_acc ->
        Enum.each(chunk, &upsert_member(team, &1, now))
        Progress.add_page(progress_acc, Enum.count(chunk))
      end)

    if d4h_members != [] do
      synced_d4h_ids = MapSet.new(d4h_members, & &1.d4h_member_id)
      mark_retired(team, synced_d4h_ids, now)
    end

    {total_count, progress}
  end

  # D4H leaves deleted members out of `GET /members`. Attendance and letters point at
  # them, so they stay, marked as left today, a day like every leave date. If D4H lists
  # one again, the upsert takes its `endsAt` back. An empty list is never a real team, so
  # `call` skips this for one.
  def mark_retired(team, synced_d4h_ids, now) do
    left_at =
      now |> Service.Period.today(team.timezone) |> Service.Convert.day_start(team.timezone)

    stale_ids =
      Member
      |> where([m], m.team_id == ^team.id and is_nil(m.left_at))
      |> StaleRows.ids(:d4h_member_id, synced_d4h_ids)

    retired = Member |> where([m], m.id in ^stale_ids) |> Repo.all()

    {count, _} =
      Member
      |> where([m], m.id in ^stale_ids)
      |> Repo.update_all(set: [left_at: left_at, updated_at: DateTime.utc_now()])

    Enum.each(retired, &RecordD4HChanges.record(:member, &1, %{&1 | left_at: left_at}))

    Logger.info("Marked #{count} members D4H no longer lists as retired for team #{team.id}")
  end

  # Every member field's values are kept (#1056), RESTRICTED ones too.
  defp upsert_member(team, d4h_member, now) do
    params = %{
      team_id: team.id,
      d4h_member_id: d4h_member.d4h_member_id,
      ref_id: d4h_member.ref_id,
      name: d4h_member.name,
      email: d4h_member.email,
      phone: d4h_member.phone,
      address: d4h_member.address,
      primary_emergency_contact: d4h_member.primary_emergency_contact,
      secondary_emergency_contact: d4h_member.secondary_emergency_contact,
      position: d4h_member.position,
      joined_at: Service.Convert.day_start(d4h_member.joined_on, team.timezone),
      left_at: Service.Convert.day_start(d4h_member.left_on, team.timezone),
      d4h_permission: d4h_member.permission,
      d4h_status: d4h_member.status,
      starts_off_call: d4h_member.starts_off_call,
      custom_values: d4h_member.custom_values
    }

    # The member stays locked from the read to the time away, so a Mark as rejoined can't land
    # between them and add it twice (#1189).
    {:ok, _saved} =
      Repo.transact(fn ->
        member = Member.lock_by(team_id: team.id, d4h_member_id: d4h_member.d4h_member_id)
        saved = if member, do: Member.update!(member, params), else: Member.insert!(params)
        RecordD4HChanges.record(:member, member, saved)
        add_time_away(team, member, saved, now)
        {:ok, saved}
      end)

    # This is how to do an actual upsert but it doesn't set updated_at correctly.
    #
    # Repo.insert!(
    #   Member.build_new_changeset(Map.new(params)),
    #   on_conflict: [set: params],
    #   conflict_target: [:team_id, :d4h_id]
    # )
  end

  # A leave date gone means they rejoined in D4H, or D4H lists them again after SAR Duty
  # marked them retired (#1189). After Mark as rejoined the copy has none already.
  defp add_time_away(team, %Member{} = member, %Member{left_at: nil} = saved, now),
    do: AddAwayPeriod.rejoined(team, saved, member.left_at, nil, now)

  defp add_time_away(_team, _member, _saved, _now), do: :none
end
