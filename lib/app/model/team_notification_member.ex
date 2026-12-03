defmodule App.Model.TeamNotificationMember do
  use App, :model

  alias App.Model.Member
  alias App.Model.Team

  # A team admin picked to get one notification (#847), while its TeamNotification is
  # :picked. Kept when they stop being a team admin; who gets it reads only those who
  # still are.
  schema "team_notification_members" do
    belongs_to :team, Team
    belongs_to :member, Member
    field :kind, Ecto.Enum, values: App.Notification.kinds()
    timestamps(type: :utc_datetime_usec)
  end
end
