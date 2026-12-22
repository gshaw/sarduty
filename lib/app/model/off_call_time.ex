defmodule App.Model.OffCallTime do
  use App, :model

  alias App.Adapter.D4H
  alias App.Model.Member
  alias App.Model.OffCallTime
  alias App.Model.Team
  alias App.Repo

  # A time a member is off call (#1267), or on call for one D4H starts off call: a copy of
  # a D4H duty, kept by the sync. One that has ended stays. D4H keeps each day of a repeat
  # as a duty of its own, and `d4h_repeat_id`, the first day's duty, holds them together.
  # Who is on call is App.Model.OnCall's to say.
  schema "off_call_times" do
    belongs_to :team, Team
    belongs_to :member, Member
    field :type, Ecto.Enum, values: [:off, :on]
    field :starts_at, :utc_datetime
    field :ends_at, :utc_datetime
    field :note, :string, redact: true
    field :d4h_duty_id, :integer
    field :d4h_repeat_id, :integer
    timestamps(type: :utc_datetime_usec)
  end

  @doc "A row's fields from a `D4H.Duty`, for an upsert."
  def fields_from(%D4H.Duty{} = duty),
    do: Map.take(duty, [:type, :starts_at, :ends_at, :note, :d4h_duty_id, :d4h_repeat_id])

  @doc "The team's times that cover `now` or are still to come, as a query."
  def open_query(%Team{} = team, now),
    do: where(OffCallTime, [t], t.team_id == ^team.id and t.ends_at > ^now)

  @doc "open_query/2's times, by member id."
  def open_by_member(%Team{} = team, now),
    do:
      team
      |> open_query(now)
      |> order_by([t], asc: t.starts_at, asc: t.id)
      |> Repo.all()
      |> Enum.group_by(& &1.member_id)
end
