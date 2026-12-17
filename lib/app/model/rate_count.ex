defmodule App.Model.RateCount do
  use App, :model

  alias App.Model.RateCount
  alias App.Repo

  # One key's count in one window, for App.RateLimit. A window is known by when it ends,
  # so a past window's row never matches the current one, pruned or not.
  @primary_key false
  schema "rate_counts" do
    field :expires_at, :utc_datetime, primary_key: true
    field :key, :string, primary_key: true, redact: true
    field :count, :integer
  end

  @doc "The key's count in the window ending at `expires_at`."
  def get(key, expires_at) do
    RateCount
    |> where([r], r.expires_at == ^expires_at and r.key == ^key)
    |> select([r], r.count)
    |> Repo.one() || 0
  end

  @doc """
  Adds one in a single statement, so two servers adding at once get different counts.
  Returns the new count, or nil when it was already at `last`.
  """
  def add(key, expires_at, last) do
    add_one = from r in RateCount, where: r.count < ^last, update: [inc: [count: 1]]

    {_count, rows} =
      Repo.insert_all(RateCount, [%{key: key, expires_at: expires_at, count: 1}],
        on_conflict: add_one,
        conflict_target: [:expires_at, :key],
        returning: [:count]
      )

    case rows do
      [%RateCount{count: count}] -> count
      [] -> nil
    end
  end

  @doc "Deletes the counts whose window is over. Returns how many."
  def prune(now) do
    {count, _} = RateCount |> where([r], r.expires_at <= ^now) |> Repo.delete_all()
    count
  end
end
