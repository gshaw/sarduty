defmodule Web.StyleGuideHTML do
  use Web, :html

  import Web.Components.ActionBar
  import Web.Components.AIWriting
  import Web.Components.ActivityMap, only: [activity_map: 1]
  import Web.Components.ActivityPanel
  import Web.Components.ActivityTable
  import Web.Components.Breadcrumbs
  import Web.Components.Chart
  import Web.Components.CopyButton
  import Web.Components.CustomFields
  import Web.Components.D4H
  import Web.Components.DragList
  import Web.Components.FieldDefinitions
  import Web.Components.EmailPreview
  import Web.Components.FileDrop
  import Web.Components.Files, only: [add_files: 1, file_grid: 1, file_list: 1, upload_tile: 1]
  import Web.Components.FilterBar
  import Web.Components.GridOrList
  import Web.Components.GroupRule
  import Web.Components.Columns
  import Web.Components.MemberLetter
  import Web.Components.MilestoneList
  import Web.Components.OpenInMaps
  import Web.Components.OpenOnDevice
  import Web.Components.OrgLogo
  import Web.Components.PageActions
  import Web.Components.Pagination
  import Web.Components.PersonHead
  import Web.Components.Email
  import Web.Components.Phone, only: [phone: 1]
  import Web.Components.Private
  import Web.Components.Place, only: [place_field: 1]
  import Web.Components.Reply, only: [reply: 1]
  import Web.Components.ReportPage, only: [report_page: 1]
  import Web.Components.ReportPhotos
  import Web.Components.RowLink
  import Web.Components.Search, only: [search_box: 1]
  import Web.Components.Scanner
  import Web.Components.StatSwitch
  import Web.Components.Table
  import Web.Components.ChoiceSwitch, only: [choice_switch: 1]
  import Web.Components.ThemeSwitch, only: [theme_switch: 1]
  import Web.Components.WalletBadges

  alias App.Mailer.ActivityMailer
  alias Web.StyleGuideHTML.SampleData

  # Pages take a suffix, so the Button page doesn't clash with <.button>.
  embed_templates "style_guide_html/*"
  embed_templates "style_guide_html/pages/*", suffix: "_page"

  # The Writing page shows docs/writing.md, so agents and the guide read the same rules.
  @writing_path Path.expand("../../../docs/writing.md", __DIR__)
  @external_resource @writing_path
  @writing_html @writing_path
                |> File.read!()
                |> MDEx.to_html!(extension: [table: true, tasklist: true, header_id_prefix: ""])

  def writing_html, do: Phoenix.HTML.raw(@writing_html)

  # The guide's groups, in the side nav's order: {group, title, about, [{page, title, about}]}.
  # A group lists its pages at /styles/<group>, A to Z. A page is also its template name,
  # and its path is the name with dashes, except About, which is /styles itself.
  def groups do
    [
      {:foundations, "Foundations",
       "The guide's principles, and what every page shares: colour, type, space, and words.",
       [
         {:index, "About", "What the guide is for and the principles behind it."},
         {:colour, "Colour", "Every token in light and dark, what each is for, and its class."},
         {:focus, "Focus", "The yellow keyboard focus on everything you can reach."},
         {:icons, "Icons", "The small set of icons, their sizes, and when to use one."},
         {:layout, "Layout", "The page header, how wide content goes, and the layout classes."},
         {:logo, "Logo", "The logo's forms, sizes, and files."},
         {:spacing, "Spacing", "The 8 spaces on a 4px grid, and their classes."},
         {:typography, "Typography", "The type scale, headings, body text, numbers, and links."},
         {:values, "Values", "Every formatter for dates, times, numbers, and quantities."},
         {:writing, "Writing",
          "The rules and glossary for every word a person reads. Agents follow it."}
       ]},
      {:components, "Components", "The parts pages are built from, one per page.",
       [
         {:action_bar, "Action bar", "The one button for a long list of checked rows."},
         {:activity_panel, "Activity panel", "An activity's day and time, counts, and reply."},
         {:ai_writing, "AI writing",
          "Asks in plain words, and AI's replies, beside what it changes."},
         {:band, "Band", "The result of a check, big and in colour."},
         {:banner, "Banner", "Something true about the page until it changes."},
         {:breadcrumbs, "Breadcrumbs", "Where a page sits under its section."},
         {:button, "Button", "Kinds, sizes, states, and rows of buttons."},
         {:callout, "Callout", "Advice set apart beside a form field."},
         {:card, "Card", "A box for one topic: on a dashboard, or under a result."},
         {:chart, "Chart",
          "Columns, lines, a calendar, a week grid, a bar list, and a photo grid."},
         {:combobox, "Combobox", "A select you type into, for a long list."},
         {:confirm_dialog, "Confirm dialog", "A question before a change that can't be undone."},
         {:copy_button, "Copy button", "Copies the value before it."},
         {:detail_list, "Detail list", "Key facts about one record."},
         {:drag_list, "Drag list", "Rows people put in order, by dragging or the keyboard."},
         {:duration_input, "Duration input", "How long something takes, typed as people say it."},
         {:email, "Email", "An email address to reach someone by, with a copy button."},
         {:email_preview, "Email preview", "An email or text as members get it."},
         {:empty_state, "Empty state", "Why a list is empty and what to do."},
         {:error_summary, "Error summary", "What to fix in a form after a failed save."},
         {:field_definitions, "Field definitions",
          "An index of custom fields, and one field's page."},
         {:file_drop, "File drop", "Drop, paste, or select a file to upload."},
         {:filter_bar, "Filter bar", "Search and filters above a long list."},
         {:forms, "Forms",
          "Fields that wait for Save: text, select, date, checkboxes, and radios."},
         {:grid_or_list, "Grid or list", "Files as pictures or as a table."},
         {:map, "Map", "A dot per activity on a Mapbox map."},
         {:member_letter, "Member letter", "A member's tax credit letter for a year."},
         {:milestone_list, "Milestone list", "What a member reached, and the day."},
         {:open_in_maps, "Open in maps", "A place in the account's maps app."},
         {:open_on_device, "Open on device",
          "A QR code beside a page, to open it on a phone or iPad."},
         {:org_logo, "Org logo", "A team's or organization's logo, or its initials."},
         {:page_actions, "Page actions", "The buttons under a title or a heading."},
         {:pagination, "Pagination", "Pages under a long table."},
         {:person_head, "Person head", "A member's photo, name, standing, and facts."},
         {:phone, "Phone", "A phone number with a copy button, and Call and Text buttons."},
         {:place, "Place", "An address box that finds places and takes a pin."},
         {:private, "Private", "Contact details blurred until tapped."},
         {:qr_scanner, "QR scanner", "Scan ID cards with the phone's camera."},
         {:reply, "Reply", "A member's answer to an invitation."},
         {:rich_text, "Rich text", "Text with bold, italics, links, and lists."},
         {:row_link, "Row link", "A list row that goes to one place."},
         {:search, "Search", "Find a team's records and pages from the top bar."},
         {:side_nav, "Side navigation", "An area's pages, down the left of each page in it."},
         {:spinner, "Spinner", "Says what slow thing is happening."},
         {:stat, "Stat", "A number, what it counts, and how it compares."},
         {:stat_switch, "Stat switch", "A list's split as counts, each one a filter."},
         {:switches, "Switches",
          "Settings that save when tapped: on or off, one of a few, and the theme."},
         {:table, "Table", "Dense rows, sorting, header groups, and row groups."},
         {:tabs, "Tabs", "Pages about one record, a link each."},
         {:tag, "Tag", "A word or two of status."},
         {:toast, "Toast", "The result of what the person did. It comes and goes."},
         {:top_bar, "Top bar", "The main sections and the account menu."},
         {:wallet_badges, "Wallet badges", "Apple's and Google's own Add to Wallet badges."},
         {:warning_text, "Warning text", "A consequence people must know before they act."}
       ]},
      {:patterns, "Patterns", "Whole screens from the app, built from the components.",
       [
         {:build_a_group_rule, "Build a group rule", "An editor inside a page."},
         {:downloads, "Downloads", "What opens in the browser, and what saves."},
         {:filter_a_list, "Filter a list", "Filters, a summary line, a table, and pages."},
         {:fix_form_errors, "Fix form errors", "A settings form after a failed save."},
         {:page_slots, "Page slots", "Where everything on a page goes, and its actions."}
       ]}
    ]
  end

  def page_path(:index), do: "/styles"
  def page_path(page), do: "/styles/" <> (page |> Atom.to_string() |> String.replace("_", "-"))

  # What /styles/<slug> shows: {:group, group}, {:page, page}, or nil.
  def find(slug) do
    path = "/styles/" <> slug

    Enum.find_value(groups(), fn {group, _title, _about, pages} = g ->
      if page_path(group) == path,
        do: {:group, g},
        else: find_page(pages, path)
    end)
  end

  defp find_page(pages, path) do
    Enum.find_value(pages, fn {page, _title, _about} ->
      page_path(page) == path && {:page, page}
    end)
  end

  # The Table page's Columns that stay put: one table, filtered and not.
  def fit_rows do
    [
      %{name: "Avery Chen", reply: "Signed up", replied: "Nov 4, 09:20"},
      %{name: "Drew Patel", reply: "Can't make it", replied: "Nov 3, 13:20"},
      %{name: "Harper Nguyen", reply: "Signed up", replied: "Nov 5, 15:20"},
      %{name: "Cameron Ruiz", reply: "No reply", replied: nil}
    ]
  end

  # A page's template is its name with _page, as embed_templates names it.
  def template(page), do: String.to_existing_atom("#{page}_page")

  # The group a page or group belongs to, for the side nav and the breadcrumbs.
  def group_of(current) do
    Enum.find(groups(), fn {group, _title, _about, pages} ->
      group == current || Enum.any?(pages, &(elem(&1, 0) == current))
    end)
  end

  # A page's or group's title, for the browser tab and the breadcrumbs.
  def page_title(current) do
    {_group, title, _about, pages} = group_of(current)

    case List.keyfind(pages, current, 0) do
      {_page, page_title, _about} -> page_title
      nil -> title
    end
  end

  # The side nav and the phone's Menu: the groups, the open one marked, then its pages.
  # Links as Web.Navigation makes them.
  def nav_sections(current) do
    {open, _title, _about, pages} = group_of(current)

    groups =
      for {group, title, _about, _pages} <- groups(), do: nav_link(group, title, current, open)

    pages = for {page, title, _about} <- pages, do: nav_link(page, title, current, nil)

    [groups, pages]
  end

  defp nav_link(key, label, current, open) do
    %{
      key: Atom.to_string(key),
      label: label,
      path: page_path(key),
      current: key == current,
      open: key == open and key != current,
      count: nil
    }
  end

  # The logo files that uv run assets/brand/draw_logo.py writes, and where each goes.
  def logo_files do
    [
      {"sarduty-logo.svg", "Stacked, with rounded corners. Pages that show the logo."},
      {"sarduty-logo-square.svg",
       "Stacked, square corners. The source for phones and Google, which round it themselves."},
      {"sarduty-logo-square.png",
       "1024 pixels. Google's business profile, which crops it to a circle."},
      {"apple-touch-icon.png", "180 pixels. The phone home screen."},
      {"sarduty-logo-96.png", "The login email, shown at 48 pixels."},
      {"sarduty-favicon.svg", "SD. The browser tab."},
      {"priv/static/favicon.ico",
       "SD at 16, 32, and 48 pixels, for browsers that ask for it by name."},
      {"priv/apple/sarduty_logo.png", "Apple Wallet's logo and icon for a team with no logo."}
    ]
  end

  # The icon set, one row per file in assets/icons, with its use.
  def icons do
    [
      {"chevron-left", "Back link, previous page"},
      {"chevron-right", "Breadcrumb separator, next page"},
      {"chevron-down", "Details and menus that open"},
      {"external-link",
       "A link that leaves SAR Duty, such as Open in D4H or Open in Google Maps"},
      {"copy", "Copy the value before it"},
      {"alarm-clock", "Snooze a Needs attention item, before its row's chevron"},
      {"menu", "Open the top bar's menu on a phone"},
      {"x", "Close a toast, remove a chip, close the phone menu"},
      {"circle-check", "Success banners, toasts, and bands"},
      {"check", "The example that works, in Change photo's guide"},
      {"info", "Info banners and bands"},
      {"triangle-alert", "Warning banners, warning text, and bands"},
      {"circle-alert", "Danger banners, error toasts, and bands"},
      {"log-in", "Log in, and a member arrived on Take attendance"},
      {"log-out", "A member left, on Take attendance"},
      {"search", "Search, in the top bar and a filter bar"},
      {"funnel", "Filters, on a filter bar"},
      {"upload", "Drop a file, in a file drop"},
      {"file",
       "A file in a file drop that is not a photo, an email's attachment, and a file with no picture"},
      {"calendar-plus", "Add to calendar, in the arrow's place"},
      {"map-pin", "Open in Google Maps or Apple Maps, in the arrow's place"},
      {"monitor", "Theme: System"},
      {"sun", "Theme: Light"},
      {"moon", "Theme: Dark"},
      {"printer", "Print ID card, in the arrow's place"},
      {"download", "Save an ID card's front or back image, in the arrow's place"},
      {"clock", "Hours milestones"},
      {"cake", "Years milestones"},
      {"life-buoy", "Incidents milestones"},
      {"key", "Adminland, in the team picker"},
      {"palette", "Style guide, in the team switcher"},
      {"inbox", "A dev server's Outbox, in the team switcher"},
      {"building-complex", "An organization, in the team switcher"},
      {"scan-line", "Start scanning, on the QR scanner"},
      {"rotate-ccw-square", "Rotate left, a certificate photo or a member's photo"},
      {"rotate-cw-square", "Rotate right, a certificate photo or a member's photo"},
      {"bold", "Bold, in rich text"},
      {"italic", "Italic, in rich text"},
      {"link", "Link, in rich text"},
      {"list", "Bulleted list, in rich text, and List on Grid or list"},
      {"layout-grid", "Grid, on Grid or list"},
      {"lock", "A file only team admins see, on its blurred picture"},
      {"list-ordered", "Numbered list, in rich text"},
      {"grip-vertical", "The handle that drags a row, in a drag list"},
      {"chart-column", "A built-in report that draws columns, on New report"},
      {"chart-bar", "A built-in report that draws bars, on New report"}
    ]
  end

  def button_kinds do
    [
      {:primary, "Primary"},
      {:secondary, "Secondary"},
      {:success, "Success"},
      {:danger, "Danger"},
      {:link, "Link"}
    ]
  end

  # The tags table on the Tag page, one row per <.badge> kind.
  def tag_kinds do
    [
      %{
        kind: :default,
        sample: "Not published",
        look: "Tinted grey",
        means: "A plain state. Nothing to do.",
        examples: "Draft, Not published, Inactive"
      },
      %{
        kind: :primary,
        sample: "Refreshed",
        look: "Tinted blue",
        means: "Worth knowing, not a problem.",
        examples: "New, Refreshed, Team admin, You"
      },
      %{
        kind: :success,
        sample: "Qualified",
        look: "Tinted green",
        means: "Good, done, or meets the rule.",
        examples: "Qualified, Letter sent, Active"
      },
      %{
        kind: :warning,
        sample: "12 days",
        look: "Solid amber",
        means: "Needs action soon.",
        examples: "Expires in 12 days, Missing hours, Key owner leaving"
      },
      %{
        kind: :danger,
        sample: "Expired",
        look: "Solid red",
        means: "Wrong or blocked now.",
        examples: "Expired, Not signed up, Key refused"
      },
      %{
        kind: :outline,
        sample: "Primary hours",
        look: "Outlined",
        means: "An activity's own tag. Data, not status.",
        examples: "Whatever the team uses: Rope, Marine, Avalanche"
      },
      %{
        kind: :kinds,
        look: "Solid, the kind's colour",
        means: "The kind of activity, shown on its own, such as beside a title.",
        examples: "Incident, Exercise, Event, and Chores for a chore activity"
      },
      %{
        kind: :markers,
        look: "Marker",
        means: "The kind of activity in a table column, where every row has one.",
        examples: "The same four words"
      }
    ]
  end

  def type_scale do
    [
      {"2xl", 32, 40, "Page title (h1), big numbers"},
      {"xl", 24, 32, "Section heading (h2)"},
      {"lg", 19, 28, "Subheading (h3), lead text, legends"},
      {"md", 16, 24, "Body, labels, inputs, buttons"},
      {"sm", 14, 20, "Tables, hints, breadcrumbs, small buttons"},
      {"xs", 12, 16, "Tags, column group labels, captions"}
    ]
  end

  defdelegate values, to: Web.StyleGuideHTML.Values, as: :all
  defdelegate value_rows(functions), to: Web.StyleGuideHTML.Values, as: :rows

  def spacing do
    [
      {1, 4, "Tag padding, label to input"},
      {2, 8, "Gaps between buttons in a row, hint to input"},
      {3, 12, "Table cell sides, a picture to its words"},
      {4, 16, "Paragraph spacing, card padding, title to content"},
      {6, 24, "Between form fields, page gutter"},
      {8, 32, "Between sections of a page, page bottom"},
      {12, 48, "Above a section heading in the guide"},
      {16, 64, "Top of a page, under the top bar"}
    ]
  end

  # The palette comes from assets/css/tokens.css, the file the app uses, as
  # [{group, [{token, light, dark, use}]}]. The guide loads the app's stylesheet, so its
  # swatches are the app's colours.
  @tokens_path Path.expand("../../../assets/css/tokens.css", __DIR__)
  @external_resource @tokens_path
  @tokens_css File.read!(@tokens_path)

  @palette @tokens_css
           |> String.split("\n")
           |> Enum.reduce([], fn line, groups ->
             group = Regex.run(~r{/\* group: (.+?) \*/}, line)
             token = Regex.run(~r{--([a-z-]+): light-dark\((#\w+), (#\w+)\); /\* (.+?) \*/}, line)

             case {group, token, groups} do
               {[_, name], _, _} ->
                 [{name, []} | groups]

               {nil, [_, n, l, d, use], [{g, tokens} | rest]} ->
                 [{g, [{n, l, d, use} | tokens]} | rest]

               _ ->
                 groups
             end
           end)
           |> Enum.map(fn {group, tokens} -> {group, Enum.reverse(tokens)} end)
           |> Enum.reverse()

  def palette, do: @palette

  # The class a token is most often used as: text for text colours, border for rules, and
  # bg for surfaces and fills. Any property works: border-danger-text, text-incident.
  @text_tokens ~w(text text-muted link link-hover success-text danger-text)
  @border_tokens ~w(border border-subtle)

  def token_class(token) when token in @text_tokens, do: "text-" <> token
  def token_class(token) when token in @border_tokens, do: "border-" <> token
  def token_class(token), do: "bg-" <> token

  defdelegate chart_columns(), to: SampleData
  defdelegate custom_field_rows(), to: SampleData
  defdelegate custom_field_definitions(), to: SampleData
  defdelegate chart_hours(), to: SampleData
  defdelegate chart_days(), to: SampleData
  defdelegate chart_week(), to: SampleData
  defdelegate chart_members(), to: SampleData
  defdelegate photo_grid(), to: SampleData
  defdelegate chart_map(), to: SampleData

  defdelegate letters(), to: SampleData

  # An update as Send an update shows it, from the mailer's own HTML.
  def sample_update_email do
    ActivityMailer.update_preview(
      SampleData.panel_activity(),
      SampleData.sample_team(),
      %{name: "Avery Chen", email: "avery@example.com"},
      "Bring your harness and helmet. We meet at the Murrin Park lot, not the hall.",
      :signed_up
    )
  end

  @doc "A sent tax credit letter's email, for the Outbox form of the email preview."
  def sample_letter_email do
    %{
      from: "SAR Duty <noreply@sarduty.com>",
      to: "Cameron Ruiz <cameron.ruiz@example.com>",
      subject: "Your 2025 tax credit letter from Coast Range Search and Rescue Society",
      date: "Nov 6, 10:04:12",
      text: """
      Attached is your 2025 tax credit letter from Coast Range Search and Rescue Society.

      You need 200 or more eligible hours in the year to claim the search and rescue volunteers amount, line 31240 of your tax return. Hours from other search and rescue teams and volunteer fire departments count toward the 200. Keep this letter in case the CRA asks for it.
      """,
      attachments: [
        %{id: 1, name: "coast-range-sar-2025-cameron-ruiz.pdf", size: 48_200, href: nil}
      ]
    }
  end

  defdelegate panel_activity(), to: SampleData
  defdelegate panel_now(), to: SampleData
  defdelegate panel_counts(), to: SampleData
  defdelegate sample_page(), to: SampleData
  defdelegate sample_filters(), to: SampleData
  defdelegate sample_activity_view(), to: SampleData
  defdelegate sample_filter_page(), to: SampleData
  defdelegate sample_kinds(), to: SampleData
  defdelegate sample_whens(), to: SampleData
  defdelegate sample_period_filters(), to: SampleData
  defdelegate sample_periods(), to: SampleData
  defdelegate sample_period_boxes(), to: SampleData
  defdelegate sample_hours(), to: SampleData
  defdelegate sample_statuses(), to: SampleData
  defdelegate rule_sentence_rules(), to: SampleData
  defdelegate rule_rows(), to: SampleData
  defdelegate rule_options(), to: SampleData
  defdelegate qualification_options(), to: SampleData
  defdelegate settings_form(), to: SampleData

  def rule_preview do
    [
      {"Avery Chen",
       "Holds OFA Level 1 and GSAR Member, which meets both endorsements in the rule.",
       "Added Mar 2, 2024", nil},
      {"Casey Dhillon", "Wilderness First Aid expires Nov 12, 2025.",
       "Renewal course booked for Nov 1, 2025", 12},
      {"Devon Okafor", "No First Aid qualification.",
       "Last held OFA Level 1, expired Jun 30, 2024", nil}
    ]
  end

  defdelegate activities(), to: SampleData
  defdelegate sample_team(), to: SampleData
  defdelegate sample_files(), to: SampleData
  defdelegate sample_file_names(), to: SampleData
  def sample_file_src, do: &SampleData.sample_file_src/1

  attr :id, :string, required: true
  attr :upload, :map, required: true

  @doc "The Files tab's top, with the parts Web.Components.FilesTab renders, for /styles/file-drop."
  def list_drop_demo(assigns) do
    ~H"""
    <.list_drop id={@id} upload={@upload}>
      <.add_files id={@id} upload={@upload} team_admin?={true} />
      <.file_grid
        id={"#{@id}-grid"}
        files={Enum.take(sample_files(), 4)}
        team={sample_team()}
        on={{:activity, 1}}
        src={sample_file_src()}
      >
        <:uploading>
          <.upload_tile
            :for={entry <- @upload.entries}
            id={"#{@id}-upload-#{entry.ref}"}
            entry={entry}
            adding={entry.done?}
          />
        </:uploading>
      </.file_grid>
    </.list_drop>
    """
  end

  defdelegate sample_user(), to: SampleData
  defdelegate sample_managed_teams(), to: SampleData
  defdelegate sample_member_logins(), to: SampleData
  defdelegate sample_switchers(), to: SampleData
  defdelegate sample_nav_area(), to: SampleData
  defdelegate sample_nav_sections(), to: SampleData
  defdelegate sample_member(), to: SampleData
  defdelegate sample_search_groups(), to: SampleData
  defdelegate sample_search_recent(), to: SampleData
  defdelegate place_form(values \\ %{}), to: SampleData
  defdelegate sample_past_places(), to: SampleData
  defdelegate sample_mapbox_places(), to: SampleData
end
