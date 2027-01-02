defmodule Web.HomePageLive do
  use Web, :live_view_marketing_layout

  alias App.Model.Team
  alias App.Operation.CreateDemo
  alias Web.Components.HomeMockups

  # The page has 3 readers: a team admin deciding whether to sign up, someone verifying a
  # tax credit letter (the CRA), and a reviewer checking who issues the Wallet passes
  # (Google). The app changes fast, so the copy says what each feature is for, not how it
  # works. The pictures are made up.

  def mount(_params, _session, socket) do
    teams =
      case socket.assigns.current_user do
        nil -> []
        user -> Team.get_managed_by(user.email, DateTime.utc_now())
      end

    {:ok,
     assign(socket,
       page_title: "Less paperwork for search and rescue teams",
       page_description:
         "Tax credit letters, ID cards on members' phones, attendance at the door, equipment checks, and reports, for search and rescue teams.",
       teams: teams,
       members: socket.assigns[:member_logins] || [],
       organizations: socket.assigns[:user_organizations] || [],
       # Try a demo (#857) shows once SAR Duty's own Records key is set.
       demo?: CreateDemo.on?()
     )}
  end

  def render(assigns) do
    ~H"""
    <div class="home">
      <section class="home-hero">
        <div class="home-wrap">
          <div class="home-hero-split">
            <div>
              <h1 id="home-title">Less paperwork for search and rescue teams</h1>
              <p class="home-lead">
                SAR Duty builds on your team's D4H records and sends your changes back to D4H.
                Email tax credit letters, put ID cards on members' phones, take attendance at the
                door, and check your equipment. Members reply to activities and look up their own
                hours.
              </p>
            </div>
            <.start
              id="start-top"
              current_user={@current_user}
              teams={@teams}
              members={@members}
              organizations={@organizations}
              demo?={@demo?}
            />
          </div>
          <%!-- A phone leaves it out once you are logged in, so the made-up team never sits
                where your own should be (#224). --%>
          <HomeMockups.dashboard class={@current_user && "home-hide-phone"} />
        </div>
      </section>

      <section class="home-section">
        <div class="home-wrap">
          <div class="home-feature">
            <div>
              <h2>Tax credit letters</h2>
              <p>
                Make a tax credit letter for each member from the hours they gave, then email them
                all at once.
              </p>
              <p>
                Each letter has a QR code. It opens a page at
                <a href={Web.VerifyHost.url()}>verify.sarduty.com</a>
                with the hours your team published, so the CRA can verify the letter.
              </p>
              <p class="home-limit">Tax credit letters are for teams in Canada.</p>
            </div>
            <HomeMockups.letter />
          </div>
          <div class="home-feature is-flipped">
            <div>
              <h2>ID cards on members' phones</h2>
              <p>
                Each team issues ID cards to its own members, who carry them in Apple Wallet or
                Google Wallet.
              </p>
              <p>
                Anyone can verify a card by scanning its QR code. Once a member retires, their card
                reads Not active.
              </p>
              <p class="home-limit">
                SAR Duty turns ID cards on for your team. Email
                <a href="mailto:support@sarduty.com">support@sarduty.com</a> to ask.
              </p>
            </div>
            <HomeMockups.id_card />
          </div>
          <div class="home-feature">
            <div>
              <h2>Attendance at the door</h2>
              <p>
                Scan ID cards as members arrive and leave, on a phone or an iPad at the hall. No
                card? Find the member by name.
              </p>
              <p>
                Anyone who logs in to your team can take attendance. A team admin checks it, then
                sends it to your team's D4H records in one step.
              </p>
            </div>
            <HomeMockups.take_attendance />
          </div>
          <div class="home-feature is-flipped">
            <div>
              <h2>Equipment checks</h2>
              <p>
                Put a sticker on each truck, AED, or radio. A member scans it with their phone, then
                answers each line of the checklist: OK, Problem, or Skip.
              </p>
              <p>See which checks are due, which were missed, and which problems are still open.</p>
              <p class="home-limit">Checklists are in beta, so how they work will change.</p>
            </div>
            <HomeMockups.check />
          </div>
          <div class="home-feature">
            <div>
              <h2>Reports</h2>
              <p>
                More than 30 reports are built in, such as hours by member and awards that expire
                soon. Copy one to change what it shows, or download it as a CSV.
              </p>
              <p>
                Describe the report you want, and AI writing makes it. AI never sees your members or
                their records.
              </p>
            </div>
            <HomeMockups.report />
          </div>
        </div>
      </section>

      <section class="home-section is-alt" id="home-more">
        <div class="home-wrap">
          <h2>Everything a team admin keeps track of</h2>
          <p class="home-lead">
            Turn on what your team uses, such as member logins, chores, or safety reports.
          </p>
          <div class="home-more">
            <section :for={{part, features} <- more()}>
              <h3>{part}</h3>
              <dl>
                <div :for={{name, text} <- features}>
                  <dt>{name}</dt>
                  <dd>{text}</dd>
                </div>
              </dl>
            </section>
          </div>
        </div>
      </section>

      <section class="home-section" id="home-coming">
        <div class="home-wrap">
          <div class="home-measure">
            <h2>Get involved</h2>
            <p class="home-lead">
              SAR Duty is in active development and grows with the teams that use it.
            </p>
            <p class="home-lead">
              Email Andrew Wallwork or Gerry Shaw:
              <a href="mailto:support@sarduty.com">support@sarduty.com</a>
              <br /> See the code:
              <a id="home-github" href="https://github.com/gshaw/sarduty">github.com/gshaw/sarduty</a>
            </p>
          </div>
        </div>
      </section>

      <section :if={!@current_user} class="home-section is-alt">
        <div class="home-wrap home-end">
          <.start
            id="start-end"
            current_user={@current_user}
            teams={@teams}
            members={@members}
            organizations={@organizations}
            demo?={@demo?}
          />
        </div>
      </section>
    </div>
    """
  end

  # What has shipped, beyond the pictures above, grouped as the side navigation is, then
  # what covers the whole team. 1 or 2 sentences each, for what the reader gets.
  defp more do
    [
      {"Activities",
       [
         {"Activities and replies",
          "Add an activity, ask members for a reply, and see who signed up. Members reply from the email without logging in."},
         {"Calendar",
          "See a month of incidents, exercises, and events. Members can add any of them to their own calendar."},
         {"Templates",
          "Add each weekly exercise from a template. It fills in the times, place, equipment, tags, and members."},
         {"Travel",
          "Record how each member got to an incident. SAR Duty works out the km for the round trip from home, and members confirm theirs."}
       ]},
      {"Members",
       [
         {"Members",
          "See each member's standing, hours, and when they last attended. Find who has not attended in 90 days, or the time you set."},
         {"Groups",
          "Write rules for who belongs in a group, such as active members with First Aid. See who to add or remove, and why, then send the changes in one step."},
         {"Qualifications and certificates",
          "See which awards expire soon. Members send a photo of a new certificate, and a team admin accepts it."},
         {"Milestones",
          "See who reached 100 hours, 5 years, or 25 incidents, in time to thank them at the next meeting."},
         {"Member photos",
          "Ask everyone with no photo to add one. They add it from a phone, and a team admin checks it first."},
         {"Emergency contacts",
          "Call or text a member's emergency contacts from their page. Members see only their own."},
         {"Member logins",
          "Members log in to see their own hours, qualifications, ID card, and letters. They keep their mobile number and address up to date."},
         {"Membership letters",
          "With ID cards on, a member downloads a letter that says they are in good standing. Anyone they give it to can verify it."}
       ]},
      {"Equipment, chores, and safety",
       [
         {"Equipment",
          "Know where each item is, who holds it, and what retiring members still have. Scan a barcode to add an item to an activity."},
         {"Files",
          "Keep photos and documents with an activity or an item. A manual on a model shows on every item of that model."},
         {"Chores",
          "Members log the time they give outside activities, such as fixing a truck. It counts toward their tax credit letter once a team admin accepts it."},
         {"Safety reports",
          "Members report an injury, damage, or a near miss, with photos. A team admin accepts each report, or declines it with a reason."}
       ]},
      {"The whole team",
       [
         {"Needs attention",
          "The Dashboard lists what waits for a team admin, such as draft activities, no-shows, or certificates to accept."},
         {"Whiteboard",
          "Post a short note for everyone on the team, such as when the next pager test is. Set the last day it shows."},
         {"Change history",
          "See what changed on a member, an activity, or an item, and when. A change made in SAR Duty says who made it."},
         {"Custom fields",
          "See and fill in the fields your team or organization adds, such as an agency file number. SAR Duty says which ones an incident still needs before you publish it."},
         {"Organizations",
          "An organization of several teams sees their totals in a space of its own, and never their members."}
       ]}
    ]
  end

  attr :id, :string, required: true
  attr :current_user, :map, default: nil
  attr :teams, :list, required: true
  attr :members, :list, required: true
  attr :organizations, :list, required: true
  attr :demo?, :boolean, default: false

  # The page's one call to action, the same box for everyone at the top, and again at the
  # end for a visitor. A visitor gets Sign up a team and Log in, which share one row at
  # every width. Once logged in, it's your teams, your own membership for a member, your
  # organization for someone who runs one, or why you have none. Try a demo is a link on
  # its own line under every one; /demo warns a logged-in user first.
  defp start(assigns) do
    ~H"""
    <div id={@id} class="home-start">
      <%= cond do %>
        <% @current_user == nil -> %>
          <p class="home-start-title">Start with your team</p>
          <p>
            Sign up with your team's D4H access key. You need Owner or Editor access in D4H.
            <span :if={@demo?}>Or try it first on a made-up team of your own, with no sign-up.</span>
          </p>
          <div class="home-cta">
            <.button navigate={~p"/signup"} variant={:primary}>Sign up a team</.button>
            <.button navigate={~p"/login"}>Log in</.button>
          </div>
        <% @teams != [] -> %>
          <.yours noun="team" rows={for t <- @teams, do: {t.name, ~p"/teams/#{t}"}} />
        <% @members != [] -> %>
          <.yours
            noun="membership"
            rows={for m <- @members, do: {m.team.name, ~p"/teams/#{m.team}/me"}}
          />
        <% @organizations != [] -> %>
          <.yours noun="organization" rows={for o <- @organizations, do: {o.name, ~p"/orgs/#{o}"}} />
        <% true -> %>
          <p class="home-start-title">You are not on a team yet</p>
          <p>
            SAR Duty found no team you can open with this email. Check the email your team has for
            you, or ask a team admin to check your access.
          </p>
          <div class="home-cta">
            <.button navigate={~p"/signup"} variant={:primary}>Sign up a team</.button>
          </div>
      <% end %>
      <p :if={@demo?} class="action">
        <.a id={"#{@id}-demo"} navigate={~p"/demo"}>Try a demo</.a>
      </p>
    </div>
    """
  end

  attr :noun, :string, required: true
  attr :rows, :list, required: true, doc: "each one's name and address"

  # "Your team" over one, "Your teams" over more, as the team picker says it. They stack, one
  # to a row, however many there are.
  defp yours(assigns) do
    ~H"""
    <p class="home-start-title">Your {@noun}{if length(@rows) > 1, do: "s"}</p>
    <ul class="home-teams">
      <li :for={{name, path} <- @rows}>
        <.button navigate={path} variant={:primary}>{name}</.button>
      </li>
    </ul>
    """
  end
end
