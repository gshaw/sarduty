defmodule Web.Search do
  @moduledoc """
  What global search (#473) finds for the person searching, and where each result opens.
  App.ViewData.Search matches and ranks; this decides the kinds they may see, from the
  `access` of the page each kind opens, and adds the side navigation's pages.

  Every team page for one record, `/teams/:subdomain/…/:id`, is a kind here or is in
  `not_searched/0` with a reason; test/web/search_test.exs checks it. See docs/search.md.
  """
  use Phoenix.VerifiedRoutes,
    endpoint: Web.Endpoint,
    router: Web.Router,
    statics: Web.static_paths()

  alias App.Model.Standing
  alias App.Model.TaxCreditLetter
  alias App.Model.Team
  alias App.ViewData.Search
  alias Web.Components.TeamSettingsTabs
  alias Web.UserAuth

  # The page each kind opens. Its `access` decides who finds the kind.
  @live_views %{
    member: Web.MemberLive,
    activity: Web.ActivityLive,
    equipment: Web.EquipmentItemLive,
    qualification: Web.QualificationLive,
    group: Web.GroupLive,
    endorsement: Web.EndorsementFormLive,
    template: Web.TemplateLive,
    chore: Web.ChoreLive,
    certificate: Web.CertificateLive,
    safety_report: Web.SafetyReportLive,
    report: Web.ReportLive,
    # A published PDF (#970) opens its form on its activity, or its letter.
    document: Web.ActivityOrgFormLive
  }

  @doc "The page each kind of record opens."
  def live_views, do: @live_views

  @doc "Team pages for one record that search leaves out, and why."
  def not_searched,
    do: %{
      Web.TaxCreditLetterLive => "A member's letter for a year: search its ID instead.",
      Web.Settings.ChoreCategoryFormLive => "A setting, found from Team settings.",
      Web.Settings.PlaceFormLive => "A setting, found from Team settings.",
      Web.Settings.FieldLive => "A field's details, found from Team settings' Fields tab.",
      Web.FormLive => "A team's own forms are few, all on its Forms page.",
      Web.GroupRuleLive => "A group rule: find the group, then its rule.",
      Web.OutboxLive => "Only a demo has an Outbox, and its banner links it.",
      Web.EquipmentBrandLive =>
        "A brand, found from Equipment settings, or from an item that has it.",
      Web.EquipmentModelLive => "A model, found from an item that has it, or from its brand.",
      Web.EquipmentPlaceLive => "An item place or a category, found from an item in it.",
      Web.ActivityFileLive => "A file on an activity: find the activity, then its Files tab.",
      Web.EquipmentFileLive => "A file on an item: find the item, then its Files tab.",
      Web.EquipmentModelFileLive => "A file on a model: find an item that has the model.",
      Web.ChecklistLive => "A team's checklists are few, all on its Checks page.",
      Web.CheckLive => "A check of an item: find the item, then its Checks tab."
    }

  @doc """
  The groups for `query` on `team`, best first, each hit with its `path`. `sections` is the
  side navigation the person sees, from Web.Navigation.sections/3, so pages they can't open
  never show. `team_admin?` and `member?` are as the page assigned them.
  """
  def run(team, query, opts) do
    team_admin? = Keyword.fetch!(opts, :team_admin?)
    member? = Keyword.fetch!(opts, :member?)

    search_opts = [
      kinds: kinds(team, team_admin?, Keyword.fetch!(opts, :member?)),
      pages: pages(team, Keyword.get(opts, :sections, []), team_admin?),
      now: Keyword.get(opts, :now, DateTime.utc_now())
    ]

    team
    |> Search.run(query, search_opts)
    |> Enum.map(fn group ->
      %{
        group
        | hits: Enum.map(group.hits, &shown(&1, group.kind, team, team_admin?)),
          more?: group.more? and list_opens?(group.kind, team_admin?, member?)
      }
    end)
  end

  # The list each kind's "All …" link opens, when the viewer opens it too.
  @lists %{
    member: Web.MemberCollectionLive,
    activity: Web.ActivityCollectionLive,
    equipment: Web.EquipmentCollectionLive,
    qualification: Web.QualificationCollectionLive,
    report: Web.ReportCollectionLive
  }

  defp list_opens?(kind, team_admin?, member?) do
    case Map.fetch(@lists, kind) do
      {:ok, live_view} ->
        live_view |> UserAuth.page_access() |> UserAuth.opens?(team_admin?, member?)

      :error ->
        true
    end
  end

  @recent 5

  @doc """
  The recent picks (#473) from `keys`, the browser's list of `"kind:id"` strings, newest
  first, as one group, or `[]`. Takes the same options as run/3, so a pick this person can't
  open, on another team, or gone, is left out.
  """
  def recent(team, keys, opts) when is_list(keys) do
    team_admin? = Keyword.fetch!(opts, :team_admin?)

    search_opts = [
      kinds: kinds(team, team_admin?, Keyword.fetch!(opts, :member?)),
      pages: pages(team, Keyword.get(opts, :sections, []), team_admin?)
    ]

    keys =
      keys
      |> Enum.flat_map(&parse_key/1)
      |> Enum.uniq()
      |> Enum.take(@recent)

    case Search.find(team, keys, search_opts) do
      [] ->
        []

      hits ->
        [
          %{
            kind: :recent,
            more?: false,
            hits: Enum.map(hits, &shown(&1, &1.kind, team, team_admin?))
          }
        ]
    end
  end

  def recent(_team, _keys, _opts), do: []

  # "member:12" or "page:tax-credit-letters", from the browser, so nothing is trusted: the
  # kind must be one search knows, and a record's id a number, or a built-in report's slug.
  defp parse_key(key) when is_binary(key) do
    with [kind, id] <- String.split(key, ":", parts: 2),
         {:ok, kind} <- parse_kind(kind),
         {:ok, id} <- parse_id(kind, id) do
      [{kind, id}]
    else
      _other -> []
    end
  end

  defp parse_key(_key), do: []

  defp parse_kind(text) do
    case Enum.find(Search.kinds(), &(Atom.to_string(&1) == text)) do
      nil -> :error
      kind -> {:ok, kind}
    end
  end

  defp parse_id(:page, id), do: {:ok, id}

  defp parse_id(:report, id) do
    with :error <- parse_id(:saved_report, id), do: {:ok, id}
  end

  defp parse_id(_kind, id) do
    case Integer.parse(id) do
      {id, ""} -> {:ok, id}
      _other -> :error
    end
  end

  @doc """
  A hit's key for the recent picks: `"member:12"`.
  """
  def key(hit), do: "#{hit.kind}:#{hit.id}"

  @doc """
  The kinds whose page this person opens on `team`. Pages are always in: they are the ones
  they see. Chores, certificates, and safety reports only on a team with them on, as
  their pages.
  """
  def kinds(team, team_admin?, member?) do
    Enum.filter(Search.kinds(), fn
      :page -> true
      :chore -> Team.chores?(team) and opens?(:chore, team_admin?, member?)
      :certificate -> Team.certificates?(team) and opens?(:certificate, team_admin?, member?)
      # A member opens only their own report, so search finds reports for team admins.
      :safety_report -> Team.safety_reports?(team) and team_admin?
      kind -> opens?(kind, team_admin?, member?)
    end)
  end

  defp opens?(kind, team_admin?, member?),
    do: kind |> page_access() |> UserAuth.opens?(team_admin?, member?)

  # The side navigation's pages, each with the `words` that find it too, such as Get
  # help's (#780), then for team admins Team settings' tabs, under "Team settings".
  # General is the side navigation's Team settings, so it lends that link its words.
  # Pages reached from a page, such as Change logo, are left out: their words find the
  # page that holds them. Then Account settings, for everyone. See docs/search.md.
  defp pages(team, sections, team_admin?) do
    tabs = if team_admin?, do: TeamSettingsTabs.list(team), else: []
    words = Map.new(tabs, &{&1.path, &1.words})

    side =
      for link <- List.flatten(sections) do
        %{
          id: link.key,
          title: link.label,
          path: link.path,
          words: link.words ++ Map.get(words, link.path, [])
        }
      end

    Enum.concat([side, tab_pages(tabs, MapSet.new(side, & &1.path)), [account()]])
  end

  # Your own login and settings, the same on every team, from the account menu: found by
  # what it holds, for everyone. Not "reminders", which a team admin means for an
  # activity's.
  defp account do
    %{
      id: "account",
      title: "Account settings",
      path: "/account",
      words: ~w(account passkey passkeys maps Apple Google emails login password)
    }
  end

  defp tab_pages(tabs, side_paths) do
    for tab <- tabs, tab.path not in side_paths do
      %{
        id: "settings-#{tab.key}",
        title: tab.label,
        path: tab.path,
        words: tab.words,
        line: "Team settings"
      }
    end
  end

  # A hit with where it opens, and a member's standing as the person searching sees it.
  # A published PDF opens its letter, its form on its activity, or the PDF itself.
  defp shown(hit, :document, team, _team_admin?) do
    path =
      cond do
        hit.name == TaxCreditLetter.name() ->
          ~p"/teams/#{team}/tax-credit-letters/#{hit.year}/members/#{hit.member_id}"

        hit.activity_id && hit.form_id ->
          ~p"/teams/#{team}/activities/#{hit.activity_id}/forms/#{hit.form_id}"

        true ->
          ~p"/teams/#{team}/pdfs/#{hit.id}"
      end

    Map.put(hit, :path, path)
  end

  defp shown(hit, kind, team, team_admin?) do
    hit = Map.put_new(hit, :path, hit_path(kind, team, hit.id))

    if kind == :member,
      do: Map.update!(hit, :standing, &Standing.visible(&1, team_admin?)),
      else: hit
  end

  defp page_access(kind), do: @live_views |> Map.fetch!(kind) |> UserAuth.page_access()

  @doc "Where a hit opens."
  def hit_path(:member, team, id), do: ~p"/teams/#{team}/members/#{id}"
  def hit_path(:activity, team, id), do: ~p"/teams/#{team}/activities/#{id}"
  def hit_path(:equipment, team, id), do: ~p"/teams/#{team}/equipment/#{id}"
  def hit_path(:qualification, team, id), do: ~p"/teams/#{team}/qualifications/#{id}"
  def hit_path(:group, team, id), do: ~p"/teams/#{team}/groups/#{id}"
  def hit_path(:endorsement, team, id), do: ~p"/teams/#{team}/endorsements/#{id}"
  def hit_path(:template, team, id), do: ~p"/teams/#{team}/templates/#{id}"
  def hit_path(:chore, team, id), do: ~p"/teams/#{team}/chores/#{id}"
  def hit_path(:certificate, team, id), do: ~p"/teams/#{team}/certificates/#{id}"
  def hit_path(:safety_report, team, id), do: ~p"/teams/#{team}/safety-reports/#{id}"
  def hit_path(:report, team, id), do: ~p"/teams/#{team}/reports/#{id}"
  def hit_path(:document, team, id), do: ~p"/teams/#{team}/pdfs/#{id}"
  def hit_path(:page, _team, _id), do: nil

  @doc "The list a group's \"All …\" link opens, filtered by `query`, or nil when it has none."
  def more_path(:member, team, query),
    do: ~p"/teams/#{team}/members?#{[q: query, standing: "all"]}"

  def more_path(:activity, team, query),
    do: ~p"/teams/#{team}/activities?#{[q: query, when: "all"]}"

  def more_path(:equipment, team, query), do: ~p"/teams/#{team}/equipment?#{[q: query]}"
  def more_path(:qualification, team, query), do: ~p"/teams/#{team}/qualifications?#{[q: query]}"
  def more_path(:report, team, query), do: ~p"/teams/#{team}/reports?#{[q: query]}"
  def more_path(_kind, _team, _query), do: nil
end
