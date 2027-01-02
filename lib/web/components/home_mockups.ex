defmodule Web.Components.HomeMockups do
  @moduledoc """
  Pictures of SAR Duty for the public home page, drawn in HTML so they stay sharp and
  follow light and dark. Most are screens of the app at their real size, scaled down by
  `--zoom` in home.css. They use the app's own components and classes, so those parts
  change when the app does. The rest is a copy: the words, the top bar, the letter, the
  ID card, and the sticker. Change those here when the app changes them.

  Everything in them is made up: Coast Range SAR and its cast (App.CoastRange), the
  places, the hours, and the codes. Every screen, letter, card, and sticker carries a
  Sample mark, and each QR code reads "SAMPLE" and opens nothing. `picture/1` names the
  whole for a screen reader and makes the inside `inert`, so nothing in it takes focus.
  """
  use Web, :function_component

  import Web.Components.Chart, only: [bar_list: 1, stat: 1]
  import Web.Components.D4H, only: [activity_kind_mark: 1]
  import Web.Components.Reply, only: [reply: 1]
  import Web.Components.Verify, only: [fact: 1]
  import Web.Components.YetToArrive, only: [name_row: 1]

  alias App.Model.Team
  alias Web.Navigation

  # Every feature that adds a page is on, so the side navigation is the app's own, in full.
  @team %Team{
    name: "Coast Range SAR",
    subdomain: "coastrange",
    member_logins: true,
    whiteboard_enabled: true,
    d4h_whiteboard: true,
    certificates_enabled: true,
    checklists_enabled: true,
    chores_enabled: true,
    safety_reports_enabled: true,
    d4h_safety_reports: true
  }
  @society "Coast Range Search and Rescue Society"

  # One path, a run of dark squares at a time. EQRCode's own SVG is a rect for every
  # square, which made each code 38 KB of the page.
  @qr_rows "SAMPLE" |> EQRCode.encode(:m) |> Map.fetch!(:matrix) |> Tuple.to_list()
  @qr_size length(@qr_rows)
  @qr_path (for {row, y} <- Enum.with_index(@qr_rows), into: "" do
              row
              |> Tuple.to_list()
              |> Enum.with_index()
              |> Enum.chunk_by(fn {square, _x} -> square == 1 end)
              |> Enum.filter(fn [{square, _x} | _rest] -> square == 1 end)
              |> Enum.map_join(fn [{1, x} | _rest] = run ->
                "M#{x} #{y}h#{length(run)}v1h-#{length(run)}z"
              end)
            end)

  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "what the picture shows, for a screen reader"
  attr :class, :any, default: nil
  slot :inner_block, required: true

  defp picture(assigns) do
    ~H"""
    <figure id={@id} class={["home-picture", @class]} role="img" aria-label={@label}>
      <div class="home-picture-inside" inert>{render_slot(@inner_block)}</div>
    </figure>
    """
  end

  defp sample(assigns) do
    ~H"""
    <span class="home-sample">Sample</span>
    """
  end

  attr :at, :string, required: true, doc: "the address it shows"
  attr :nav, :string, required: true, doc: "the page the side navigation marks"
  slot :inner_block, required: true

  # A browser window on a team page: the top bar, the side navigation, and the page.
  defp window(assigns) do
    assigns =
      assign(assigns,
        team: @team.name,
        sections:
          Navigation.sections(
            %{kind: :team, team: @team},
            "/teams/#{@team.subdomain}#{assigns.nav}",
            team_admin?: true,
            member?: true
          )
      )

    ~H"""
    <div class="home-window">
      <div class="home-window-bar"><i></i><i></i><i></i><span>{@at}</span></div>
      <div class="home-screen">
        <div class="home-bar">
          <strong class="home-brand">SAR <b>Duty</b></strong>
          <i class="home-slash">/</i>
          <strong>{@team} <.icon name="chevron-down" size={:sm} /></strong>
          <span class="home-search">
            <.icon name="search" /> Search members, activities… <kbd>/</kbd>
          </span>
          <i class="avatar">AC</i>
        </div>
        <.compact_bar initials="AC" search />
        <div class="home-app">
          <div class="home-nav">
            <ul :for={links <- @sections}>
              <li :for={link <- links} class={link.current && "is-current"}>{link.label}</li>
            </ul>
          </div>
          <div class="home-page">{render_slot(@inner_block)}</div>
        </div>
      </div>
      <.sample />
    </div>
    """
  end

  attr :class, :any, default: nil
  attr :initials, :string, default: nil, doc: "who is logged in; nil on the verify site"
  slot :inner_block, required: true

  # A phone or an iPad: the app's compact top bar, or the verify site's, and the page.
  defp device(assigns) do
    ~H"""
    <div class={["home-device", @class]}>
      <div class="home-screen">
        <.compact_bar :if={@initials} initials={@initials} />
        <div :if={!@initials} class="home-bar">
          <strong class="home-brand">SAR <b>Duty</b></strong>
          <span class="home-bar-site">verify.sarduty.com</span>
        </div>
        <div class="home-page">{render_slot(@inner_block)}</div>
      </div>
      <.sample />
    </div>
    """
  end

  attr :initials, :string, required: true
  attr :search, :boolean, default: false, doc: "a page with the search on a phone too"

  # The top bar on a phone or an iPad: Menu, the team, and who is logged in.
  defp compact_bar(assigns) do
    assigns = assign(assigns, :team, @team.name)

    ~H"""
    <div class="home-bar is-compact">
      <span><.icon name="menu" size={:lg} /> Menu</span>
      <strong>{@team} <.icon name="chevron-down" size={:sm} /></strong>
      <span><.icon :if={@search} name="search" size={:lg} /><i class="avatar">{@initials}</i></span>
    </div>
    """
  end

  defp crest(assigns) do
    ~H"""
    <img class="home-crest" src={~p"/images/coast-range-sar.svg"} alt="" width="64" height="64" />
    """
  end

  defp portrait(assigns) do
    ~H"""
    <img
      class="home-portrait"
      src={~p"/images/sample-member.svg"}
      alt=""
      width="200"
      height="200"
    />
    """
  end

  defp qr(assigns) do
    assigns = assign(assigns, size: @qr_size, path: @qr_path)

    ~H"""
    <svg class="home-qr" viewBox={"-2 -2 #{@size + 4} #{@size + 4}"} shape-rendering="crispEdges">
      <path d={@path} />
    </svg>
    """
  end

  attr :class, :any, default: nil

  @doc "The Dashboard as a team admin sees it, in a browser window."
  def dashboard(assigns) do
    assigns =
      assign(assigns,
        team: @team.name,
        coming_up: [
          %{
            day: "Tue Apr 6",
            time: "19:00",
            kind: "exercise",
            title: "Rope rescue training",
            reply: :yes
          },
          %{
            day: "Sat Apr 10",
            time: "10:00",
            kind: "event",
            title: "Trail safety booth",
            reply: :ask
          },
          %{
            day: "Wed Apr 14",
            time: "18:00",
            kind: "exercise",
            title: "Night search exercise",
            need: "2 more needed",
            reply: :yes
          }
        ],
        attention: [
          {:danger, "2 open problems on equipment", "Radio 4 is unserviceable."},
          {:warning, "4 draft activities", "Check their attendance, then publish them."},
          {:warning, "6 awards expire within 60 days", "Record renewals in D4H."},
          {:info, "3 certificates to accept", "Look at each one, then accept or decline it."},
          {:info, "11 tax credit letters to email for 2026", "Members file by April 30."}
        ]
      )

    ~H"""
    <.picture
      id="home-dashboard"
      label="A sample Dashboard: what's coming up, and what needs attention"
      class={@class}
    >
      <.window at="sarduty.com/teams/coastrange" nav="">
        <div class="home-head">
          <.crest />
          <div>
            <strong class="title">{@team}</strong>
            <span class="hint">Refreshed 1 min ago · <u>Refresh now</u> · <u>Open in D4H</u></span>
          </div>
        </div>
        <div class="whiteboard-note is-important">
          <p class="whiteboard-text">
            Pager test Sunday at 10:00. Reply to the page so we know yours works.
          </p>
        </div>
        <div class="home-cards">
          <.coming_up id="home-dashboard" rows={@coming_up} />
          <div class="card">
            <header><strong>Needs attention</strong></header>
            <ul class="home-attention">
              <li :for={{level, title, detail} <- @attention} class={"is-#{level}"}>
                <i class="attention-mark"></i>
                <div><u>{title}</u><span class="hint">{detail}</span></div>
                <.icon name="chevron-right" size={:sm} />
              </li>
            </ul>
          </div>
        </div>
        <div class="home-stats">
          <.stat value="22" label="Activities this year" delta="3 more than this time last year" />
          <.stat value="6" label="Incidents this year" delta="2 more than this time last year" />
          <.stat value="924" label="Member hours this year" delta="61 more than this time last year" />
          <.stat value="24" label="Current members" delta="2 joined this year" />
        </div>
      </.window>
    </.picture>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true

  # The Coming up card: each activity, and the reply of the person looking.
  defp coming_up(assigns) do
    ~H"""
    <div class="card">
      <header><strong>Coming up</strong><span class="hint">Next 14 days</span></header>
      <ul class="dash-list">
        <li :for={{row, n} <- Enum.with_index(@rows)} class="dash-row">
          <div class="dash-row-when">
            <strong>{row.day}</strong><span class="hint">{row.time}</span>
          </div>
          <div class="dash-row-title">
            <.activity_kind_mark activity={%{activity_kind: row.kind}} class="text-sm" />
            <span class="with-badge">
              <u>{row.title}</u>
              <.badge :if={row[:need]} kind={:warning}>{row.need}</.badge>
            </span>
            <.reply id={"#{@id}-reply-#{n}"} state={row.reply} size={:sm} calendar_href="#" />
          </div>
        </li>
      </ul>
    </div>
    """
  end

  @doc "A tax credit letter, laid out like the PDF, and the page its QR code opens."
  def letter(assigns) do
    assigns = assign(assigns, society: @society)

    ~H"""
    <.picture
      id="home-letter"
      label="A sample tax credit letter. Its QR code opens a page that shows the same hours."
      class="home-pair"
    >
      <div class="home-letter">
        <div class="home-letter-head">
          <p>{@society}<br />123 Main St<br />Cedar Creek BC V5K 0A1</p>
          <.crest />
        </div>
        <p>To whom it may concern:</p>
        <p>Name: Cameron Ruiz<br />Address: 132 Example Road</p>
        <p>
          Cameron Ruiz volunteered with {@society} in 2026. {@society} is an eligible search and
          rescue organization under subsection 118.07(1) of the Income Tax Act.
        </p>
        <p>Primary Hours: 212 hours<br />Secondary Hours: 48 hours<br />Total Hours: 260 hours</p>
        <p>These hours come from {@society}'s attendance records.</p>
        <p>If you have questions, contact me using the details below.</p>
        <p>Certified on January 15, 2027.</p>
        <p>
          <span class="home-signature">/s/ Alex Chen</span>
          Alex Chen<br />President<br />604-555-0112<br />alex.chen@example.com
        </p>
        <div class="home-letter-verify">
          <.qr />
          <p><b>Verify this document</b><br />verify.sarduty.com/K7Q4M-2XA9H-VB3TN</p>
        </div>
        <.sample />
      </div>
      <.device class="is-phone home-verify">
        <.band kind={:success} title={"Published by #{@society}"}>Verified just now</.band>
        <div class="card">
          <strong class="heading">Tax credit letter, 2026</strong>
          <span class="hint mono">K7Q4M-2XA9H-VB3TN</span>
          <div class="card-section">
            <ul class="value-rows">
              <li><span>Name</span><strong>Cameron Ruiz</strong></li>
              <li><span>Year</span><strong>2026</strong></li>
              <li><span>Primary hours</span><strong>212 hours</strong></li>
              <li><span>Secondary hours</span><strong>48 hours</strong></li>
              <li><span>Total hours</span><strong>260 hours</strong></li>
            </ul>
          </div>
        </div>
        <p class="callout text-sm"><b>Compare these with the paper.</b></p>
      </.device>
    </.picture>
    """
  end

  @doc "An ID card as Apple Wallet draws it, and the page its QR code opens."
  def id_card(assigns) do
    assigns = assign(assigns, team: @team.name)

    ~H"""
    <.picture
      id="home-id-card"
      label="A sample ID card in a Wallet app. Its QR code opens a page that says the member is active, with their photo."
      class="home-pair"
    >
      <.pass />
      <.device class="is-phone home-verify">
        <.band kind={:success} title="Active member">Verified just now</.band>
        <div class="card">
          <div class="media"><.portrait /><strong class="heading">Cameron Ruiz</strong></div>
          <div class="card-section media">
            <.crest />
            <p>
              <strong>{@team}</strong>
              <span class="hint">Western Search and Rescue Association</span>
            </p>
          </div>
          <div class="grid grid-cols-3 gap-2 mt-4">
            <.fact label="Status">Active</.fact>
            <.fact label="Member since">Dec 2023</.fact>
            <.fact label="Valid until" class="text-right">Jul 2027</.fact>
          </div>
          <div class="card-section">
            <ul class="value-rows">
              <li><span>First aid</span><span class="hint">Expires Apr 2027</span></li>
              <li><span>Ground search and rescue</span><span class="hint">No expiry</span></li>
            </ul>
          </div>
        </div>
        <p class="callout text-sm"><b>Compare the photo with the person.</b></p>
      </.device>
    </.picture>
    """
  end

  # The card in a Wallet app, in the colors App.Operation.BuildApplePass sets.
  defp pass(assigns) do
    assigns = assign(assigns, team: @team.name)

    ~H"""
    <div class="home-pass">
      <div class="home-pass-top"><.crest /><strong>{@team}</strong></div>
      <div class="home-pass-name">
        <p><b>Member</b>Cameron Ruiz</p>
        <.portrait />
      </div>
      <div class="home-pass-facts">
        <p><b>Status</b>Active</p>
        <p><b>Member since</b>Dec 2023</p>
        <p><b>Valid until</b>Jul 2027</p>
      </div>
      <div class="home-pass-code"><.qr /><span>SAMPX-ACTVX</span></div>
      <.sample />
    </div>
    """
  end

  @doc "Taking attendance at the door on an iPad: an ID card held up to the camera."
  def take_attendance(assigns) do
    assigns =
      assign(assigns,
        recorded: [
          {"Priya Nair", "18:52"},
          {"Casey Dhillon", "18:51"},
          {"Blake Morrison", "18:49"},
          {"Harper Nguyen", "18:46"},
          {"Noor Aziz", "18:45"},
          {"Alex Chen", "18:31"}
        ],
        yet_to_arrive: [{"Avery Chen", "604-555-0120"}, {"Cameron Ruiz", "604-555-0122"}]
      )

    ~H"""
    <.picture
      id="home-door"
      label="A sample Take attendance page: an ID card held up to the camera, and who has arrived"
    >
      <.device class="is-tablet" initials="AC">
        <div>
          <strong class="title">Rope rescue training</strong>
          <span class="text-text-muted">Today 19:00–21:30 · Cedar Creek training ground</span>
        </div>
        <div class="flex gap-2">
          <.button variant={:primary} class="flex-1">Arriving</.button>
          <.button class="flex-1">Leaving</.button>
        </div>
        <div class="home-door">
          <div>
            <div class="scanner-picture home-camera">
              <.pass />
              <div class="scanner-aim"></div>
              <p class="scanner-hint">Hold the ID card in the square</p>
            </div>
            <div class="flex gap-2">
              <.button class="flex-1">Stop scanning</.button>
              <.button class="flex-1">Switch camera</.button>
            </div>
            <strong class="subheading home-hide-phone">Yet to arrive · 2 of 8 signed up</strong>
            <ul class="home-hide-phone">
              <.name_row
                :for={{{name, phone}, n} <- Enum.with_index(@yet_to_arrive)}
                id={"home-door-#{n}"}
                name={name}
              >
                <:detail>{phone}</:detail>
                <.button>Record arrival</.button>
              </.name_row>
            </ul>
          </div>
          <div>
            <strong class="heading">Recorded</strong>
            <div class="table-wrap">
              <table class="table table-striped">
                <thead>
                  <tr>
                    <th>Member</th><th>Scan</th><th class="w-px"></th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={{name, time} <- @recorded}>
                    <td>{name}</td>
                    <td class="whitespace-nowrap">Arrived {time}</td>
                    <td class="w-px"><.button size={:sm} variant={:link}>Undo</.button></td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>
        </div>
      </.device>
    </.picture>
    """
  end

  @doc "A checklist sticker, and the check it opens on a phone."
  def check(assigns) do
    assigns =
      assign(assigns,
        team: @team.name,
        sections: [
          {"Outside", [{"Tires: pressure and tread", "OK"}, {"Lights, signals, and horn", "OK"}]},
          {"Inside", [{"Seat belts", "OK"}, {"First aid kit sealed", "Problem"}]}
        ]
      )

    ~H"""
    <.picture
      id="home-check"
      label="A sample sticker for a truck, and the check it opens on a phone"
      class="home-pair"
    >
      <div class="home-sticker">
        <.qr />
        <p>
          <strong>Truck 1</strong><span>Scan to check it</span><small>{@team} · SAR Duty</small>
        </p>
        <.sample />
      </div>
      <.device class="is-phone" initials="CR">
        <div>
          <strong class="title">Check Truck 1</strong>
          <span class="lead">Ford F-550 · Hall</span>
        </div>
        <div :for={{section, lines} <- @sections}>
          <strong class="subheading">{section}</strong>
          <div :for={{line, answer} <- lines} class="home-line">
            <strong>{line}</strong>
            <div class="flex gap-2 mt-1">
              <.button
                :for={choice <- ~w(OK Problem Skip)}
                size={:sm}
                variant={pressed(choice, answer)}
              >
                {choice}
              </.button>
            </div>
          </div>
        </div>
        <.input
          type="text"
          id="home-check-note"
          name="sample"
          label="What's wrong"
          value="Seal is broken. Gauze is missing."
        />
        <div><.button variant={:success}>Save check</.button></div>
      </.device>
    </.picture>
    """
  end

  defp pressed("Problem", "Problem"), do: :danger
  defp pressed(answer, answer), do: :primary
  defp pressed(_choice, _answer), do: :secondary

  @doc "A report: how many active members hold each qualification, in a browser window."
  def report(assigns) do
    assigns =
      assign(assigns,
        rows: [
          {"Ground search and rescue", 22},
          {"First aid", 19},
          {"Rope rescue technician", 8},
          {"Swiftwater rescue technician", 6},
          {"Search manager", 3}
        ]
      )

    ~H"""
    <.picture
      id="home-report"
      label="A sample report: how many active members hold each qualification"
    >
      <.window at="sarduty.com/teams/coastrange/reports/qualification-coverage" nav="/reports">
        <div>
          <strong class="title">Qualification coverage</strong>
          <span class="lead">How many active members hold each qualification.</span>
        </div>
        <div class="flex gap-2">
          <.button variant={:primary}>Copy report</.button>
          <.button>Download CSV</.button>
        </div>
        <div class="card">
          <.bar_list
            id="home-report-bars"
            rows={for {name, n} <- @rows, do: %{label: name, value: n, text: "#{n}"}}
          />
        </div>
        <div class="table-wrap">
          <table class="table table-striped">
            <thead>
              <tr>
                <th>Qualification</th><th class="text-right">Active members</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={{name, n} <- @rows}>
                <td><u>{name}</u></td><td class="text-right">{n}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </.window>
    </.picture>
    """
  end
end
