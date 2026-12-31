defmodule Web.MemberPhoto do
  @moduledoc """
  Where a member's photo is, for an `<img>`: the team's `/members/:id/image` route, which
  a browser keeps for an hour. The path carries the photo's time (#1028), so one just
  saved shows at once. On a team that keeps copies, a page of 85 members reads SAR Duty's
  copies and never asks the team's records (#110).

  Also where a waiting photo is (#1029), `place/1`, the square a photo is placed in, and
  a decline's message as the member reads it.
  """

  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  import Web.Components.Core, only: [button: 1]

  alias App.Model.Member
  alias App.Model.MemberPhoto
  alias App.Model.Team

  def path(%Team{} = team, %Member{photo_changed_at: nil} = member),
    do: ~p"/teams/#{team}/members/#{member.id}/image"

  def path(%Team{} = team, %Member{photo_changed_at: changed_at} = member),
    do: ~p"/teams/#{team}/members/#{member.id}/image?#{[v: DateTime.to_unix(changed_at)]}"

  @doc """
  A report's photo cell (#1177), App.Report.Photo: the same path as `path/2`, or nil for
  a member with no photo. `report_url/2` is the whole link, for Download CSV.
  """
  def report_path(%Team{}, %App.Report.Photo{version: nil}), do: nil

  def report_path(%Team{} = team, %App.Report.Photo{member_id: id, version: 0}),
    do: ~p"/teams/#{team}/members/#{id}/image"

  def report_path(%Team{} = team, %App.Report.Photo{member_id: id, version: version}),
    do: ~p"/teams/#{team}/members/#{id}/image?#{[v: version]}"

  def report_url(%Team{} = team, %App.Report.Photo{} = photo) do
    case report_path(team, photo) do
      nil -> nil
      path -> Web.Endpoint.url() <> path
    end
  end

  @doc """
  A waiting photo's file, while SAR Duty keeps it: `:taken`, the photo as the member took
  it, `:cleaned`, the cleaned-up photo (#1031), or `:placed`, the square they placed.
  The path changes when the photo does.
  """
  def waiting_path(%Team{} = team, %MemberPhoto{} = photo, shape)
      when shape in [:taken, :cleaned, :placed] do
    version = DateTime.to_unix(photo.updated_at, :millisecond)
    ~p"/teams/#{team}/members/#{photo.member_id}/photo/waiting?#{[shape: shape, v: version]}"
  end

  @doc """
  A decline's message as its member reads it, after who wrote it: `Alex Chen: “Try facing
  a window.”`, or nil with no message. Expects `decided_by_user` loaded.
  """
  def decline_message(%MemberPhoto{decline_message: nil}, _team, _now), do: nil

  def decline_message(%MemberPhoto{decline_message: message} = photo, %Team{} = team, now) do
    who = Member.name_for_user(team, photo.decided_by_user, now) || "A team admin"
    "#{who}: “#{message}”"
  end

  attr :id, :string, required: true, doc: "changes with the photo, so a new one starts again"
  attr :src, :string, required: true
  attr :width, :integer, required: true
  attr :height, :integer, required: true

  attr :placed, :any,
    default: {0, %{x: 0.5, y: 0.5, side: 1.0}},
    doc: "where it starts: the middle square, or where the member placed it"

  attr :label_id, :string, required: true, doc: "the element that names the square"
  attr :hint_id, :string, default: nil, doc: "the element that says what to do with it"
  attr :preview_id, :string, default: nil, doc: "a `preview/1` that follows the square"

  @doc """
  The square the ID card shows, with the photo under the oval, and under it the tools, a
  row each: Zoom, a slider, and Rotate, Left and Right. Clean up's switch is a row under
  them, on the page (#1028); a cleaned-up photo is never placed here (#1181). The
  PhotoPlace hook (assets/js/photo_place.js) owns everything in here, so a change on the
  page leaves the photo where it was placed. It fills the form's `photo[turns]`, `photo[x]`, `photo[y]`,
  and `photo[side]`, which Service.MemberPhoto.placement/1 reads.
  """
  def place(assigns) do
    {turns, square} = assigns.placed
    assigns = assign(assigns, turns: turns, square: square)

    ~H"""
    <div
      id={"#{@id}-wrap"}
      phx-hook="PhotoPlace"
      phx-update="ignore"
      data-min-side={Service.MemberPhoto.min_share()}
      data-preview={@preview_id}
    >
      <div
        id={@id}
        class="photo-place"
        tabindex="0"
        role="group"
        aria-labelledby={@label_id}
        aria-describedby={@hint_id}
        aria-keyshortcuts="ArrowLeft ArrowRight ArrowUp ArrowDown + -"
        data-photo-frame
      >
        <img src={@src} alt="" width={@width} height={@height} draggable="false" />
        <svg class="photo-place-oval" viewBox="0 0 100 100" aria-hidden="true">
          <ellipse class="photo-place-oval-edge" cx="50" cy="40" rx="21" ry="26" />
          <ellipse class="photo-place-oval-line" cx="50" cy="40" rx="21" ry="26" />
        </svg>
      </div>
      <div class="photo-tools">
        <div class="photo-tool">
          <label for="photo-zoom" class="label">Zoom</label>
          <div class="photo-tool-controls">
            <input id="photo-zoom" type="range" min="0" max="100" value="0" data-photo-tool="zoom" />
          </div>
        </div>
        <div class="photo-tool" role="group" aria-labelledby="photo-rotate-label">
          <span id="photo-rotate-label" class="label">Rotate</span>
          <div class="photo-tool-controls">
            <.button
              id="photo-rotate-left"
              type="button"
              icon="rotate-ccw-square"
              aria-label="Rotate left"
              data-photo-tool="rotate-left"
            >
              Left
            </.button>
            <.button
              id="photo-rotate-right"
              type="button"
              icon="rotate-cw-square"
              aria-label="Rotate right"
              data-photo-tool="rotate-right"
            >
              Right
            </.button>
          </div>
        </div>
      </div>
      <input type="hidden" name="photo[turns]" value={@turns} />
      <input type="hidden" name="photo[x]" value={@square.x} />
      <input type="hidden" name="photo[y]" value={@square.y} />
      <input type="hidden" name="photo[side]" value={@square.side} />
    </div>
    """
  end

  attr :id, :string, required: true, doc: "the `preview_id` given to `place/1`"
  attr :src, :string, required: true

  @doc """
  The square as the ID card shows it, small, with no oval. `place/1`'s hook moves it as
  the photo moves, so it keeps the hook's sizes rather than the page's.
  """
  def preview(assigns) do
    ~H"""
    <div id={@id} class="photo-card" phx-update="ignore">
      <img src={@src} alt="" draggable="false" />
    </div>
    """
  end
end
