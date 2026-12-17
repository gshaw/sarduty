defmodule Web.Layouts do
  use Web, :html

  import Web.Components.CopyButton, only: [copy_button: 1]

  alias Web.Navigation

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en" data-theme={assigns[:theme]}>
      <head>
        <meta charset="utf-8" />
        <%!-- A public page sets its own, for search results and link previews. --%>
        <meta name="description" content={page_description(assigns)} />
        <%!-- Small link previews (#824): no og:image, the app icon is enough. --%>
        <meta property="og:title" content={assigns[:page_title] || "SAR Duty"} />
        <meta property="og:description" content={page_description(assigns)} />
        <meta property="og:site_name" content="SAR Duty" />
        <%!-- A saved home screen icon's label, not the page title. --%>
        <meta name="apple-mobile-web-app-title" content="SAR Duty" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={get_csrf_token()} />
        <.theme_colors theme={assigns[:theme]} />
        <.live_title suffix=" · SAR Duty">
          {assigns[:page_title] || "Untitled page"}
        </.live_title>
        <.favicon_links />
        <link rel="manifest" href="/manifest.webmanifest" />
        <link phx-track-static rel="stylesheet" href={~p"/assets/css/app.css"} />
        <script phx-track-static type="module" src={~p"/assets/js/app.js"}>
        </script>
      </head>
      <body>
        <.trial_banner />
        <div class="toolbar-anchor" aria-hidden="true"></div>
        {@inner_content}
        <.confirm_dialog />
      </body>
    </html>
    """
  end

  @doc "On every page of the trial (App.Trial)."
  def trial_banner(assigns) do
    ~H"""
    <div id="trial-banner" class="px-4 pt-4">
      <.banner kind={:warning} title="This is a trial, not the real SAR Duty">
        Nothing you change here reaches your team or D4H. Email and texts stay in the <.a href="/dev/outbox">Outbox</.a>.
      </.banner>
    </div>
    """
  end

  defp page_description(assigns),
    do: assigns[:page_description] || "Less paperwork for search and rescue teams that use D4H."

  # Public pages run edge to edge under the bar, so the home page's bands can; a page sets
  # its own width.
  def marketing(assigns) do
    ~H"""
    <.main_nav_bar {nav_assigns(assigns)} />
    <main role="main" class="under-site-bar mb-8">
      <.flash_group flash={@flash} static_changed_url={assigns[:static_changed_url]} />
      {@inner_content}
    </main>
    <.site_footer />
    """
  end

  attr :theme, :string, default: nil, doc: "from Web.Theme: light, dark, or nil for System"

  @doc """
  The browser's colour around the page, the top bar's navy, so iOS fills the area under
  the clock with it. A theme the device chose sets both.
  """
  def theme_colors(assigns) do
    ~H"""
    <meta
      :for={scheme <- ~w(light dark)}
      name="theme-color"
      media={"(prefers-color-scheme: #{scheme})"}
      content={Web.Theme.nav_color(@theme || scheme)}
    />
    """
  end

  @doc "The SD favicon and the home screen icon. See /styles/logo."
  def favicon_links(assigns) do
    ~H"""
    <link rel="icon" href="/favicon.ico" sizes="48x48" />
    <link rel="icon" href={~p"/images/sarduty-favicon.svg"} type="image/svg+xml" />
    <link rel="apple-touch-icon" href={~p"/images/apple-touch-icon.png"} />
    """
  end

  # Team and admin pages put their area's pages down the left. Account settings has one
  # page, so no side navigation. No footer: its links are for visitors, and the public
  # pages have it.
  def app(assigns) do
    {area, sections} = assigns |> nav_assigns() |> navigation()
    assigns = assign(assigns, nav_area: area, nav_sections: sections)

    ~H"""
    <.main_nav_bar {nav_assigns(assigns)}>
      <:search :if={match?(%{kind: :team}, @nav_area)}>
        <.live_component
          module={Web.Components.SearchBox}
          id="search"
          team={@nav_area.team}
          team_admin?={assigns[:team_admin?] || false}
          member?={assigns[:current_member] != nil}
          sections={@nav_sections}
          user_id={@current_user.id}
        />
      </:search>
    </.main_nav_bar>
    <%= if @nav_sections != [] do %>
      <div class="with-side-nav page-width mx-auto pt-16 px-2 mb-8">
        <.area_side_nav area={@nav_area} sections={@nav_sections} />
        <main role="main" class="side-nav-main">
          <.view_as_banner
            :if={assigns[:viewing_as]}
            member={@viewing_as}
            team={@current_team}
            team_admin?={@team_admin?}
          />
          <.demo_banner :if={assigns[:demo] && !assigns[:viewing_as]} demo={@demo} />
          <.flash_group
            flash={@flash}
            static_changed_url={assigns[:static_changed_url]}
            demo={!assigns[:viewing_as] && assigns[:demo]}
          />
          {@inner_content}
        </main>
      </div>
    <% else %>
      <main role="main" class="page-frame pt-16 mb-8">
        <.view_as_banner
          :if={assigns[:viewing_as]}
          member={@viewing_as}
          team={@current_team}
          team_admin?={@team_admin?}
        />
        <.demo_banner :if={assigns[:demo] && !assigns[:viewing_as]} demo={@demo} />
        <.flash_group
          flash={@flash}
          static_changed_url={assigns[:static_changed_url]}
          demo={!assigns[:viewing_as] && assigns[:demo]}
        />
        {@inner_content}
      </main>
    <% end %>
    """
  end

  attr :member, :map, required: true
  attr :team, :map, required: true
  attr :team_admin?, :boolean, required: true

  # On every team page while a team admin views as a member (#425), with the way out.
  # Team admin pages stay the team admin's, and say so.
  defp view_as_banner(assigns) do
    ~H"""
    <.banner kind={:warning} title={"Viewing as #{@member.name}"} id="view-as-banner" class="mb-6">
      <div class="flex flex-wrap items-center justify-between gap-4">
        <p :if={!@team_admin?} class="mb-0">
          This is what {@member.name} sees. Nothing you do here is saved or sent.
        </p>
        <p :if={@team_admin?} class="mb-0">
          This page is yours as a team admin. Pages members see show what {@member.name} sees.
        </p>
        <.button id="view-as-stop" href={~p"/teams/#{@team}/view-as"} method="delete">
          Stop viewing
        </.button>
      </div>
    </.banner>
    """
  end

  attr :demo, :map, required: true

  # On every page of a Try a demo team (#857), where View as puts its own, and of its
  # copy of WESARA (#963): whose it is, when it goes, the way between the team and its
  # organization's space, its link, its Outbox, with a count after it of what's new, as
  # tabs show one.
  # Delete this demo asks first. Show less folds it to one row with the Outbox and Delete
  # this demo, and Show more opens it again, remembered in this browser (DemoBanner).
  defp demo_banner(assigns) do
    assigns = assign(assigns, :team, assigns.demo.team)

    ~H"""
    <div id="demo-banner" phx-hook="DemoBanner">
      <.banner kind={:info} title="Your demo" id="demo-banner-full" class="demo-banner-full">
        <p>
          {@team.name} is made up, and this copy is yours alone. It sends nothing: every
          email and text it would send goes to its Outbox. It is deleted on {Service.Format.date_long(
            @demo.demo.expires_at,
            @team.timezone
          )}.
        </p>
        <p :if={@demo.organization && !@demo.in_organization?} id="demo-organization">
          It belongs to {@demo.organization.short_name}, a made-up organization, beside a second
          team, Silver Basin SAR. You are one of its organization admins: <.a
            id="demo-organization-link"
            navigate={~p"/orgs/#{@demo.organization}"}
          >open {@demo.organization.short_name}'s space</.a>.
        </p>
        <p :if={@demo.organization && @demo.in_organization?} id="demo-organization">
          {@demo.organization.short_name} is its made-up organization, with {@team.name} and a
          second team, Silver Basin SAR. You are one of its organization admins: <.a
            id="demo-team-link"
            navigate={~p"/teams/#{@team}"}
          >back to {@team.name}</.a>.
        </p>
        <p id="demo-link">
          <.copy_button
            id="demo-link-copy"
            value={@demo.link}
            label="Copy the demo's link"
            text="Copy its link to open it on another device."
          />
        </p>
        <div class="flex flex-wrap items-center gap-2">
          <button type="button" id="demo-banner-collapse" class="link mr-2" data-demo-toggle>
            Show less
          </button>
          <.button id="demo-outbox" navigate={@demo.outbox_path}>
            Outbox<.badge :if={@demo.new > 0} id="demo-outbox-new" kind={:warning}>
              {@demo.new}
            </.badge>
          </.button>
          <.button
            id="demo-delete"
            variant={:danger}
            href={~p"/teams/#{@team}/demo"}
            method="delete"
            data-confirm={delete_demo_confirm()}
          >
            Delete this demo
          </.button>
        </div>
      </.banner>
      <div id="demo-banner-row" class="banner demo-banner-row" role="region" aria-label="Your demo">
        <span class="demo-banner-name"><.icon name="info" />Your demo</span>
        <span id="demo-expires" class="hint">
          Until {Service.Format.date_long(@demo.demo.expires_at, @team.timezone)}
        </span>
        <div class="demo-banner-actions">
          <button type="button" id="demo-banner-expand" class="link mr-2" data-demo-toggle>
            Show more
          </button>
          <.button id="demo-row-outbox" size={:sm} navigate={@demo.outbox_path}>
            Outbox<.badge :if={@demo.new > 0} id="demo-row-outbox-new" kind={:warning}>
              {@demo.new}
            </.badge>
          </.button>
          <.button
            id="demo-row-delete"
            size={:sm}
            variant={:danger}
            href={~p"/teams/#{@team}/demo"}
            method="delete"
            data-confirm={delete_demo_confirm()}
          >
            Delete this demo
          </.button>
        </div>
      </div>
    </div>
    """
  end

  defp delete_demo_confirm,
    do: "Delete this demo? It goes at once, for anyone with its link, and you are logged out."

  # The verify site: a navy bar with the host beside it, so it doesn't look like the app,
  # and the host is what a checker is told to look for. No app navigation, no login. The
  # footer credits SAR Duty quietly. An organization's scan page puts its brand in the bar
  # and its name in the footer, and leaves the check itself alone: it works for any card.
  def verify(assigns) do
    assigns = assign(assigns, :organization, assigns[:organization])

    ~H"""
    <header class="verify-bar sticky top-0 z-30">
      <div class="max-w-md mx-auto px-4 h-12 flex items-center justify-between gap-4">
        <a :if={@organization == nil} href="/" class="brand">SAR <span>Duty</span></a>
        <a
          :if={@organization}
          id="verify-organization"
          href={~p"/orgs/#{@organization}"}
          class="flex items-center gap-2 font-semibold"
        >
          <img
            :if={@organization.logo_at}
            src={Web.OrganizationController.logo_url(@organization)}
            alt=""
            class="size-8 shrink-0"
          />
          {@organization.short_name}
        </a>
        <span id="verify-host" class="verify-host">{Web.VerifyHost.host()}</span>
      </div>
    </header>
    <main role="main" class="max-w-md mx-auto px-4 pt-6 pb-8">
      <.flash_group flash={@flash} static_changed_url={assigns[:static_changed_url]} />
      {@inner_content}
    </main>
    <footer id="verify-footer" class="max-w-md mx-auto px-4 pb-8 text-center text-xs text-text-muted">
      <span :if={@organization} id="verify-footer-organization">
        <a :if={@organization.website} href={@organization.website} class="hover:underline">{@organization.name}</a>
        <span :if={!@organization.website}>{@organization.name}</span> ·
      </span>
      Powered by <a href={Web.Endpoint.url()} class="hover:underline">{Web.Endpoint.host()}</a>
      ·
      <a id="verify-footer-privacy" href={Web.Endpoint.url() <> "/privacy"} class="hover:underline">Privacy</a>
      ·
      <a id="verify-footer-terms" href={Web.Endpoint.url() <> "/terms"} class="hover:underline">Terms</a>
    </footer>
    """
  end

  # One task done with a phone or iPad in hand, such as logging in: one centred column at
  # every width under the compact bar, and no footer links to wander off to. narrow_tool is
  # the wider column, for a tool with a list. See /styles/layout.
  def narrow(assigns), do: narrow_page(assign(assigns, :size, :form))
  def narrow_tool(assigns), do: narrow_page(assign(assigns, :size, :tool))

  defp narrow_page(assigns) do
    ~H"""
    <.main_nav_bar {nav_assigns(assigns)} size={@size} />
    <main role="main" class={["m-auto px-2 pt-16 mb-8", column_width(@size)]}>
      <.flash_group flash={@flash} static_changed_url={assigns[:static_changed_url]} />
      {@inner_content}
    </main>
    <.dev_footer size={@size} />
    """
  end

  @doc "The column a size of page stops at: the narrow layout's two, or the app's page width."
  def column_width(:form), do: "max-w-md"
  def column_width(:tool), do: "max-w-3xl"
  def column_width(:wide), do: "page-width"

  attr :size, :atom, values: ~w(wide form tool)a, default: :wide

  # Login and other narrow pages have no footer, but in dev the Outbox is where login codes
  # go. App pages reach it from the team switcher instead.
  defp dev_footer(assigns) do
    assigns = assign(assigns, outbox?: dev_outbox?())

    ~H"""
    <footer
      :if={@outbox?}
      id="dev-footer"
      class={["m-auto px-2 mb-8 text-sm", column_width(@size)]}
    >
      <p class="pt-4 border-t border-border-subtle">
        Development: <.a href="/dev/outbox" external={true}>Outbox</.a>
      </p>
    </footer>
    """
  end

  @doc "Whether email is kept in the Outbox at /dev/outbox, as in development."
  def dev_outbox? do
    Application.get_env(:sarduty, :dev_routes) == true and
      Application.get_env(:sarduty, App.Mailer)[:adapter] == App.Adapter.Outbox
  end

  # The public pages' footer. The verify site is a separate host, so its link is a full URL.
  defp site_footer(assigns) do
    ~H"""
    <footer id="site-footer" class="page-frame mb-8">
      <p class="pt-4 border-t border-border-subtle">
        <.a id="footer-home" navigate={~p"/"}>SAR Duty</.a>
        · <.a id="footer-verify" href={Web.VerifyHost.url()}>Verify an ID card</.a>
        · <.a id="footer-terms" navigate={~p"/terms"}>Terms</.a>
        · <.a id="footer-privacy" navigate={~p"/privacy"}>Privacy</.a>
        · <.a id="footer-agents" navigate={~p"/agents"}>Agents</.a>
        · <.a id="footer-changelog" navigate={~p"/changelog"}>Changelog</.a>
      </p>
    </footer>
    """
  end

  # What the top bar and the side navigation need from a page's assigns. Pages that don't
  # load a user have none.
  defp nav_assigns(assigns) do
    %{
      current_user: assigns[:current_user],
      current_team: assigns[:current_team],
      current_organization: assigns[:current_organization],
      current_member: assigns[:current_member],
      viewing_as: assigns[:viewing_as],
      team_admin?: assigns[:team_admin?] || false,
      managed_teams: assigns[:managed_teams] || [],
      member_logins: assigns[:member_logins] || [],
      user_organizations: assigns[:user_organizations] || [],
      current_path: assigns[:current_path]
    }
  end

  # The page's area and its pages, for the bar, the side navigation, and the phone menu.
  # Web.Navigation decides both.
  defp navigation(assigns) do
    area =
      Navigation.area(assigns.current_path, assigns.current_team, assigns.current_organization)

    sections =
      Navigation.sections(area, assigns.current_path,
        team_admin?: assigns.team_admin?,
        member?: assigns.current_member != nil
      )

    {area, sections}
  end

  attr :current_user, :map, default: nil
  attr :current_team, :map, default: nil
  attr :current_organization, :map, default: nil
  attr :current_member, :map, default: nil
  attr :viewing_as, :map, default: nil
  attr :team_admin?, :boolean, default: false
  attr :managed_teams, :list, default: []
  attr :member_logins, :list, default: []
  attr :user_organizations, :list, default: []
  attr :current_path, :string, default: nil
  attr :size, :atom, default: :wide

  attr :pages, :list,
    default: nil,
    doc: "the Menu's links on a page outside every area, such as the style guide's"

  slot :search,
    doc:
      "the search, before the avatar or Log in (#473): a field on a desktop, an icon below 1024px"

  slot :menu_foot, doc: "after the Menu's links, such as the style guide's theme switch"

  # The top bar (#406): the logo, a faint slash, and the area's name with the team switcher
  # on it (#779), and your avatar on the right, which opens the account menu. Outside every
  # area (home, terms, privacy, the style guide), a logged-in person's bar names their
  # team, with the switcher on it and nothing marked, so the name always opens the way
  # back. Below 1024px (#471) the Menu button on the left holds the area's pages, or the
  # style guide's, logged in or not, the area's name alone sits in the middle with the
  # switcher on it, and the avatar stays on the right. Its menus share one details name,
  # so opening one closes the others. See /styles/top-bar.
  def main_nav_bar(assigns) do
    {area, sections} = navigation(assigns)
    sections = assigns.pages || sections

    bar_area =
      area ||
        Navigation.outside_area(
          assigns.current_user,
          assigns.current_team,
          assigns.member_logins,
          assigns.user_organizations
        )

    {switch_rows, person} =
      if user = assigns.current_user do
        {Navigation.switch_rows(
           user.is_admin,
           assigns.managed_teams,
           assigns.member_logins,
           assigns.user_organizations,
           area
         ), Navigation.person(user, own_member(assigns), assigns.member_logins)}
      else
        {[], nil}
      end

    assigns =
      assign(assigns,
        bar_area: bar_area,
        sections: sections,
        switch_rows: switch_rows,
        person: person
      )

    ~H"""
    <.site_bar size={@size}>
      <:links :if={@bar_area}>
        <span class="site-bar-slash" aria-hidden="true">/</span>
        <.team_switcher :if={@switch_rows != []} name={@bar_area.name} rows={@switch_rows} />
        <span :if={@switch_rows == []} id="nav-area" class="site-bar-area">{@bar_area.name}</span>
      </:links>
      <%= if @current_user do %>
        <div :if={@bar_area} id="phone-nav-area" class="site-bar-area-phone">
          <details
            id="phone-team-switcher"
            name="site-bar"
            class="phone-team-switcher group"
          >
            <summary aria-label={"#{@bar_area.name}, switch team"}>
              <span class="site-bar-area-name">{@bar_area[:short_name] || @bar_area.name}</span>
              <.icon name="chevron-down" size={:sm} class="group-open:rotate-180" />
            </summary>
            <nav class="site-bar-phone-panel" aria-label="Switch team">
              <.switch_menu rows={@switch_rows} id_prefix="phone-switch-" />
            </nav>
          </details>
        </div>
        <div class="site-bar-end">
          {render_slot(@search)}
          <.account_menu person={@person} />
        </div>
      <% else %>
        <div :if={@search != []} class="site-bar-end">
          {render_slot(@search)}
          <.login_link :if={!login_page?(@current_path)} />
        </div>
        <.login_link :if={@search == [] and !login_page?(@current_path)} />
      <% end %>
      <.site_bar_phone_menu :if={@sections != []}>
        <%= for {links, index} <- Enum.with_index(@sections) do %>
          <.menu_divider :if={index > 0} />
          <.nav_link :for={link <- links} link={link} id_prefix="phone-nav-" />
        <% end %>
        {render_slot(@menu_foot)}
      </.site_bar_phone_menu>
    </.site_bar>
    """
  end

  # Log in, when nobody is. After the search, on a page that has one logged out, such as
  # the style guide.
  defp login_link(assigns) do
    ~H"""
    <.a
      id="nav-login"
      kind={:custom}
      navigate={~p"/login"}
      class="site-bar-login"
    ><.icon name="log-in" size={:lg} /> Log in</.a>
    """
  end

  # On the login pages the page's own button is Log in, so the bar doesn't repeat it.
  defp login_page?(path), do: path in ["/login", "/login/code"]

  # Who the account menu shows: the person logged in, never the member they view as.
  defp own_member(%{viewing_as: nil} = assigns), do: assigns.current_member

  defp own_member(assigns) do
    Enum.find(assigns.member_logins, &(&1.team_id == assigns.current_team.id))
  end

  attr :name, :string, required: true
  attr :rows, :list, required: true, doc: "from Web.Navigation.switch_rows/5"

  # The area's name with a chevron, opening a menu of the places you can switch to.
  defp team_switcher(assigns) do
    ~H"""
    <details id="team-switcher" name="site-bar" class="site-bar-menu team-switcher relative">
      <summary id="nav-area" aria-label={"#{@name}, switch team"}>
        <span class="truncate">{@name}</span>
        <.icon name="chevron-down" size={:sm} />
      </summary>
      <div class="menu" role="menu">
        <.switch_menu rows={@rows} id_prefix="switch-" />
      </div>
    </details>
    """
  end

  attr :rows, :list, required: true, doc: "from Web.Navigation.switch_rows/5"
  attr :id_prefix, :string, required: true

  # The switcher's rows, in the bar's menu or the phone's panel: your places on top, Your
  # teams then Your organizations (#512), and SAR Duty's own rows in a navy band at the
  # foot (#779): its home page, the wordmark in its colours, then Adminland with its
  # key, the style guide, and a dev server's Outbox, so they never read as one more team.
  defp switch_menu(assigns) do
    groups = Enum.group_by(assigns.rows, & &1.kind)

    assigns =
      assign(assigns,
        teams: groups[:team] || [],
        orgs: groups[:org] || [],
        home: groups[:home] || [],
        admin: (groups[:admin] || []) ++ (groups[:styles] || []) ++ (groups[:outbox] || [])
      )

    ~H"""
    <%= if @teams != [] do %>
      <div class="caps menu-heading">{your("team", @teams)}</div>
      <.switch_link :for={row <- @teams} row={row} id_prefix={@id_prefix} />
    <% end %>
    <%= if @orgs != [] do %>
      <.menu_divider :if={@teams != []} />
      <div class="caps menu-heading">{your("organization", @orgs)}</div>
      <.switch_link :for={row <- @orgs} row={row} id_prefix={@id_prefix} />
    <% end %>
    <div class="switch-band">
      <.switch_link :for={row <- @home} row={row} id_prefix={@id_prefix} />
      <.menu_divider :if={@admin != []} />
      <.switch_link :for={row <- @admin} row={row} id_prefix={@id_prefix} />
    </div>
    """
  end

  # "Your team" over one, "Your teams" over more.
  defp your(noun, [_one]), do: "Your " <> noun
  defp your(noun, _rows), do: "Your " <> noun <> "s"

  attr :row, :map, required: true
  attr :id_prefix, :string, required: true

  # The home row is the wordmark, with what it opens beside it.
  defp switch_link(%{row: %{kind: :home}} = assigns) do
    ~H"""
    <a href={@row.path} id={@id_prefix <> @row.key} class="nav-link switch-home">
      <span class="brand">SAR <span>Duty</span></span>
      <span class="switch-note">Home page</span>
    </a>
    """
  end

  defp switch_link(assigns) do
    ~H"""
    <.link
      navigate={@row.kind not in [:styles, :outbox] && @row.path}
      href={@row.kind in [:styles, :outbox] && @row.path}
      id={@id_prefix <> @row.key}
      aria-current={@row.current && "page"}
      class={["nav-link", @row.kind in [:admin, :styles, :outbox] && "switch-admin"]}
    >
      <.icon :if={@row.kind == :admin} name="key" size={:sm} />
      <.icon :if={@row.kind == :org} name="building-complex" size={:sm} />
      <.icon :if={@row.kind == :styles} name="palette" size={:sm} />
      <.icon :if={@row.kind == :outbox} name="inbox" size={:sm} />
      {@row.label}
    </.link>
    """
  end

  attr :person, :map, required: true, doc: "from Web.Navigation.person/3"

  # Your avatar, top right at every width, opening your name and email, Account settings,
  # and Log out. The same on every team: it is about the login, not the team.
  defp account_menu(assigns) do
    ~H"""
    <details id="account-menu" name="site-bar" class="site-bar-menu account-menu relative">
      <summary aria-label="Your account">
        <span class="avatar">{@person.initials}</span>
      </summary>
      <div class="menu" role="menu">
        <div class="menu-person">
          <span class="avatar">{@person.initials}</span>
          <div class="min-w-0">
            <div :if={@person.name} class="menu-name truncate">{@person.name}</div>
            <div class="menu-note truncate">{@person.email}</div>
          </div>
        </div>
        <.menu_divider />
        <.a id="nav-account-settings" kind={:custom} navigate={~p"/account"}>Account settings</.a>
        <.menu_divider />
        <.a id="nav-log-out" kind={:custom} method="delete" href="/logout">Log out</.a>
      </div>
    </details>
    """
  end

  attr :area, :map, required: true, doc: "from Web.Navigation.area/2"
  attr :sections, :list, required: true, doc: "from Web.Navigation.sections/3"

  @doc "The area's pages down the left, as the app layout shows them. See /styles/side-nav."
  def area_side_nav(assigns) do
    ~H"""
    <.side_nav label={@area.name}>
      <:section :for={links <- @sections}>
        <.nav_link :for={link <- links} link={link} id_prefix="side-nav-" />
      </:section>
    </.side_nav>
    """
  end

  attr :link, :map, required: true
  attr :id_prefix, :string, required: true

  # One page in the side navigation or the phone menu. An open link is a section whose
  # pages are listed below it, as in the style guide.
  def nav_link(assigns) do
    ~H"""
    <.link
      navigate={@link[:href] || @link.path}
      id={@id_prefix <> @link.key}
      aria-current={@link.current && "page"}
      class={["nav-link", @link[:open] && "is-open"]}
    >
      {@link.label}
    </.link>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  attr :static_changed_url, :string,
    default: nil,
    doc: "the page to reload when SAR Duty changed since it loaded, from Web.StaticChanged"

  attr :demo, :any,
    default: nil,
    doc: "a Try a demo team's banner (Web.UserAuth), whose `arrived` says what just landed"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} class="toasts">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />
      <.flash
        :if={@demo && @demo.arrived && @demo.arrived.link?}
        id={"outbox-arrived-#{@demo.arrived.burst}"}
        kind={:info}
        title={arrived_title(@demo.arrived)}
      >
        <.a id="outbox-arrived-open" navigate={@demo.outbox_path}>Open the Outbox</.a>
        to see what members get.
      </.flash>
      <.flash
        :if={@demo && @demo.arrived && !@demo.arrived.link?}
        id={"outbox-arrived-#{@demo.arrived.burst}"}
        kind={:info}
      >
        {arrived_title(@demo.arrived)}
      </.flash>
      <.flash
        :if={@static_changed_url}
        id="static-changed"
        kind={:info}
        title="SAR Duty has a new version"
      >
        <.a id="static-changed-reload" href={@static_changed_url}>Reload this page</.a> to use it.
      </.flash>
      <.flash
        id="client-error"
        kind={:error}
        title="Server disconnected"
        phx-disconnected={show(".phx-client-error #client-error")}
        phx-connected={hide("#client-error")}
        hidden
      >
        Reconnecting… <.spinner />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="The page stopped responding"
        phx-disconnected={show(".phx-server-error #server-error")}
        phx-connected={hide("#server-error")}
        hidden
      >
        Reconnecting… <.spinner />
      </.flash>
    </div>
    """
  end

  # "4 emails arrived in your Outbox." or "3 emails and 1 text arrived in your Outbox."
  defp arrived_title(%{emails: emails, texts: texts}) do
    [
      emails > 0 && Service.Format.count(emails, one: "%d email", many: "%d emails"),
      texts > 0 && Service.Format.count(texts, one: "%d text", many: "%d texts")
    ]
    |> Enum.filter(& &1)
    |> Service.Format.and_list()
    |> Kernel.<>(" arrived in your Outbox.")
  end
end
