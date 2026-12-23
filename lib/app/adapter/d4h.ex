defmodule App.Adapter.D4H do
  alias App.Adapter.D4H
  alias App.Model.Coordinate
  alias App.Model.Event
  alias App.Model.Team
  alias App.Staging

  require Logger

  def default_region, do: "api.team-manager.ca.d4h.com"

  # SAR Duty Records (docs/records.md) keeps a team's records when it has no D4H. It
  # serves D4H's v3 API, with a few writes D4H lacks, so a team on it is called through
  # this adapter like any other.
  @records_host "records.sarduty.com"

  @doc "The host of SAR Duty Records. Dev can point it elsewhere with RECORDS_HOST."
  def records_host, do: Application.get_env(:sarduty, :records_host, @records_host)

  @doc """
  The services a team's records can live in, as `{label, api_host}` for a select: each
  D4H region, then SAR Duty Records. SAR Duty only ever calls these hosts.
  """
  def services do
    regions()
    |> Enum.sort()
    |> Enum.map(fn {region, host} -> {"D4H #{region}", host} end)
    |> Enum.concat([{"SAR Duty Records (experimental)", records_host()}])
  end

  def service_hosts, do: Enum.map(services(), &elem(&1, 1))

  @doc "Where a team's records live: `:d4h` or `:records`. Takes a team, an api host, or either atom."
  def service(%Team{d4h_api_host: api_host}), do: service(api_host)
  def service(api_host) when is_binary(api_host) or is_nil(api_host), do: service_of(api_host)
  def service(service) when service in [:d4h, :records], do: service

  defp service_of(api_host) do
    if api_host == records_host(), do: :records, else: :d4h
  end

  def records?(team_or_host), do: service(team_or_host) == :records

  @doc ~s(The service's name in text people read: "D4H" or "SAR Duty Records".)
  def service_name(team_or_host) do
    case service(team_or_host) do
      :d4h -> "D4H"
      :records -> "SAR Duty Records"
    end
  end

  @doc ~s(The team's key, in text people read: "D4H access key" or "Records access key".)
  def key_name(team_or_host) do
    case service(team_or_host) do
      :d4h -> "D4H access key"
      :records -> "Records access key"
    end
  end

  @doc """
  An error from the service in text people read, naming who refused or did not answer:
  "D4H refused it: Forbidden (403)" or "SAR Duty Records did not answer. Try again." A
  refusal keeps the service's own reason, since the fix is usually there.
  """
  def error_text(team_or_host, %D4H.Error{status: status} = error) when status in 400..499,
    do: "#{service_name(team_or_host)} refused it: #{Exception.message(error)}"

  def error_text(team_or_host, _error),
    do: "#{service_name(team_or_host)} did not answer. Try again."

  @doc """
  Where to unpublish an activity, so attendance can change: on its page in SAR Duty, with
  the button that page shows the team (#585).
  """
  def unpublish_text(team_or_host) do
    case service(team_or_host) do
      :d4h -> "Unpublish it with Change activity first."
      :records -> "Unpublish it with Change activity on the activity's page first."
    end
  end

  # D4H's API hosts, as D4H documents them: https://api.team-manager.us.d4h.com/v3/docs
  # and https://help.d4h.com/article/374-api-quick-start-guide.
  def regions do
    %{
      "America" => "api.team-manager.us.d4h.com",
      "Canada" => "api.team-manager.ca.d4h.com",
      "Europe" => "api.team-manager.eu.d4h.com",
      "Pacific" => "api.team-manager.ap.d4h.com",
      "Staging" => "api.team-manager.st.d4h.com"
    }
  end

  # TODO: rename build_ with team_, e.g., team_url(@current_team, "/dashboard")
  def build_url(team, path \\ "/dashboard") do
    team_manager_host =
      String.replace_prefix(team.d4h_api_host, "api.", "#{team.subdomain}.")

    "https://#{team_manager_host}#{path}"
  end

  def activity_url(team, activity) do
    activity_path =
      case activity.activity_kind do
        "incident" -> "incidents"
        "event" -> "events"
        "exercise" -> "exercises"
      end

    build_url(team, "/team/#{activity_path}/view/#{activity.d4h_activity_id}")
  end

  def member_url(member) do
    build_url(member.team, "/team/members/view/#{member.d4h_member_id}")
  end

  def equipment_url(team, item) do
    build_url(team, "/team/equipment/view/#{item.d4h_equipment_id}")
  end

  # D4H's web app calls qualifications courses.
  def qualification_url(team, qualification) do
    build_url(team, "/team/courses/view/#{qualification.d4h_qualification_id}")
  end

  def build_context_from_team(%Team{} = team) do
    [access_key: team.d4h_access_key, api_host: team.d4h_api_host, d4h_team_id: team.d4h_team_id]
    |> build_context()
    |> Req.Request.put_private(:team_id, team.id)
  end

  def build_context(access_key: access_key, api_host: api_host, d4h_team_id: d4h_team_id) do
    [
      base_url: base_url(api_host) <> "/team/#{d4h_team_id}",
      headers: %{"User-Agent" => "sarduty.com"},
      auth: {:bearer, access_key || ""},
      # Req 0.6+ no longer asks for gzip by default. api_host is always one of
      # D4H.services(), so decompressing is safe, and 1000-record pages are large.
      compressed: true
    ]
    |> Keyword.merge(test_options())
    |> Req.new()
    |> Req.Request.put_private(:d4h_team_id, d4h_team_id)
    |> Req.Request.put_private(:write_service, write_service(api_host))
    |> report_rate_limits()
  end

  # Who takes a write D4H and Records take differently, such as a member's photo (#1028).
  # D4H's own form goes only to a D4H region. Any other host speaks Records' API: SAR
  # Duty Records, a dev one behind RECORDS_HOST, and the throwaway one the Records repo's
  # bin/check-sarduty runs this adapter against.
  defp write_service(api_host) do
    if api_host in Map.values(regions()), do: :d4h, else: :records
  end

  # D4H sends no rate-limit headers, so a 429 is the only sign of a limit. This step goes
  # ahead of Req's retry, which would otherwise retry it unseen. Honeybadger groups them
  # into one error, and its first email is the cue to slow down; the event counts them.
  defp report_rate_limits(request),
    do: Req.Request.prepend_response_steps(request, d4h_rate_limit: &report_rate_limit/1)

  @doc false
  def report_rate_limit({request, %Req.Response{status: 429} = response}) do
    details = %{
      d4h_team_id: Req.Request.get_private(request, :d4h_team_id),
      host: request.url.host,
      path: request.url.path,
      retry_after: response |> Req.Response.get_header("retry-after") |> List.first()
    }

    Logger.warning("D4H rate limit (429): #{inspect(details)}")

    Event.record!(:d4h_rate_limited,
      team_id: Req.Request.get_private(request, :team_id),
      data: details
    )

    response
    |> D4H.Error.exception()
    |> Honeybadger.notify(metadata: details, fingerprint: "d4h-429")

    {request, response}
  end

  def report_rate_limit({request, response}), do: {request, response}

  # config/test.exs routes every request to `Req.Test`, so no test reaches D4H.
  defp test_options, do: Application.get_env(:sarduty, App.Adapter.D4H, [])

  @doc """
  Who the key belongs to, and what D4H lets it do on `d4h_team_id`, or on its first
  team when that's nil. `{:error, :refused}` when D4H turns the key down (401, 403, or
  no team), and `{:error, :unreachable}` for anything else, so a good key isn't blamed
  for an outage.
  """
  def fetch_whoami(opts) do
    access_key = Keyword.fetch!(opts, :access_key)
    api_host = Keyword.fetch!(opts, :api_host)

    context = whoami_context(access_key, api_host)

    case Req.get(context, url: "/whoami", retry: false) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        case D4H.WhoAmI.build(body) do
          %D4H.WhoAmI{} = whoami ->
            add_permissions(context, whoami, api_host, opts[:d4h_team_id] || whoami.d4h_team_id)

          _ ->
            {:error, :refused}
        end

      {:ok, %{status: status}} when status in [401, 403] ->
        {:error, :refused}

      _ ->
        {:error, :unreachable}
    end
  end

  defp base_url(api_host) do
    # A copied team's key works on production's Records.
    if api_host == @records_host and Staging.on?(),
      do: raise("Staging called production's Records.")

    "https://#{api_host}/v3"
  end

  defp whoami_context(access_key, api_host) do
    [
      base_url: base_url(api_host),
      headers: %{"User-Agent" => "sarduty.com"},
      auth: {:bearer, access_key || ""}
    ]
    |> Keyword.merge(test_options())
    |> Req.new()
    |> report_rate_limits()
  end

  @doc """
  Makes a demo team in SAR Duty Records from a cast (#857): `{:ok, %{d4h_team_id:,
  access_key:, ids:, organization_id:}}`, with `ids` mapping each row's key to its
  Records id, and the id of the organization the cast made or joined (#1003), or
  `{:error, %D4H.Error{}}`. Records' `/v3/sarduty` route, with SAR Duty's own key, as
  delete_records_team/1. The cast's format is Records' `CreateDemoTeam`.
  """
  def create_demo_team(%{} = cast) do
    with {:ok, key} <- sarduty_key() do
      context = whoami_context(key, records_host())

      case Req.post(context,
             url: "/sarduty/demo-teams",
             json: cast,
             retry: false,
             receive_timeout: 60_000
           ) do
        {:ok, %{status: 200, body: %{"id" => id, "key" => team_key, "ids" => ids} = body}} ->
          {:ok,
           %{
             d4h_team_id: id,
             access_key: team_key,
             ids: ids,
             organization_id: body["organizationId"]
           }}

        result ->
          {:error, write_error(result)}
      end
    end
  end

  @doc "Whether SAR Duty has its own Records key, so it can make and delete teams there."
  def records_sarduty_key?, do: match?({:ok, _key}, sarduty_key())

  defp sarduty_key do
    case Application.get_env(:sarduty, :records_sarduty_key) do
      key when is_binary(key) and key != "" -> {:ok, key}
      _none -> {:error, D4H.Error.exception("SAR Duty has no key for Records.")}
    end
  end

  @doc """
  Tells SAR Duty Records a team was deleted in SAR Duty (#889). Records switches it off
  now and deletes it 7 days on; until then a Records admin can switch it back on. Takes
  SAR Duty's own key, never the team's. `:ok`, also when Records has no such team, or
  `{:error, error}`.
  """
  def delete_records_team(%Team{d4h_team_id: d4h_team_id}) do
    with {:ok, key} <- sarduty_key() do
      context = whoami_context(key, records_host())

      case Req.delete(context, url: "/sarduty/teams/#{d4h_team_id}", retry: false) do
        {:ok, %{status: status}} when status in [200, 404] -> :ok
        result -> {:error, write_error(result)}
      end
    end
  end

  # The account's /whoami has no rights; the team's /team/{id}/whoami sends them in
  # `context.permissions` (#727). Records sends none, and a key for another team has
  # none to read here.
  defp add_permissions(context, whoami, api_host, d4h_team_id) do
    if records?(api_host) or d4h_team_id not in whoami.d4h_team_ids do
      {:ok, whoami}
    else
      case Req.get(context, url: "/team/#{d4h_team_id}/whoami", retry: false) do
        {:ok, %{status: 200, body: %{"context" => %{"permissions" => %{} = permissions}}}} ->
          {:ok, %{whoami | permissions: permissions}}

        {:ok, %{status: status}} when status in [401, 403] ->
          {:error, :refused}

        _ ->
          {:error, :unreachable}
      end
    end
  end

  @doc """
  A member's photo at D4H's ORIGINAL size, as D4H or Records keeps it, uncropped: up to
  2400 px when SAR Duty set it (#1028). `{:ok, bytes, content_type}`, or
  `{:error, reason}` when there is none (D4H answers 204, Records 404) or no answer came.
  """
  def fetch_member_original(context, member_id) do
    case Req.get(context, url: "/members/#{member_id}/image", params: [size: "ORIGINAL"]) do
      {:ok, %{status: 200, body: <<_::binary-size(1), _::binary>> = bytes} = response} ->
        content_type = response |> Req.Response.get_header("content-type") |> List.first()
        {:ok, bytes, content_type || "image/jpeg"}

      {:ok, response} ->
        {:error, response}

      {:error, exception} ->
        {:error, exception}
    end
  end

  def fetch_member_image(context, member_id) do
    response =
      Req.get!(context, url: "/members/#{member_id}/image", params: [size: "PREVIEW"])

    if response.status == 200 do
      {:ok, response.body, "member-#{member_id}.png"}
    else
      {:error, response}
    end
  end

  def fetch_team_image_document(context) do
    response =
      Req.get!(context,
        url: "/documents",
        params: [
          profile: true,
          target_resource_type: "Team"
        ]
      )

    if response.status == 200 do
      case List.first(response.body["results"]) do
        nil -> {:ok, nil}
        result -> {:ok, D4H.Document.build(result)}
      end
    else
      {:error, response}
    end
  end

  def download_document(context, document_id, file_name) do
    response =
      Req.get!(context, url: "/documents/#{document_id}/download")

    if response.status == 200 do
      {:ok, response.body, file_name}
    else
      {:error, response}
    end
  end

  @award_documents [target_resource_type: "MemberQualificationAward"]

  @doc """
  Every document attached to a qualification award: its certificate (#314). The team key
  reads RESTRICTED ones too. Records serves none yet.
  """
  def fetch_award_documents(context) do
    context
    |> reduce_pages("/documents", &D4H.Document.build/1, [], &[&1 | &2], @award_documents)
    |> Enum.reverse()
    |> Enum.concat()
  end

  @doc "The documents on one award now (#493): whether D4H has its certificate."
  def fetch_award_documents(context, d4h_award_id) do
    params = [{:target_resource_id, d4h_award_id} | @award_documents]

    context
    |> reduce_pages("/documents", &D4H.Document.build/1, [], &[&1 | &2], params)
    |> Enum.reverse()
    |> Enum.concat()
  end

  @doc "The params that pick out award documents, for the sync's list head."
  def award_documents_params, do: @award_documents

  @record_document_types ~w(Event Exercise Incident Equipment EquipmentModel)

  @doc """
  Every document on the team's activities, equipment items, and equipment models, for
  copying into Files (#1184 R48), restricted ones too, and each record's main photo
  once. D4H's API leaves open whether a list without `profile` holds main photos, so
  each type is asked for with and without, and a document in both comes once.
  """
  def fetch_record_documents(context) do
    for type <- @record_document_types, profile <- [true, false] do
      fetch_all(context, "/documents", &D4H.Document.build/1,
        target_resource_type: type,
        profile: profile
      )
    end
    |> Enum.concat()
    |> Enum.uniq_by(& &1.d4h_document_id)
  end

  @doc """
  A document's file and its content type, as D4H sends it: the file itself, not a link.
  """
  def fetch_document(context, document_id) do
    response = Req.get!(context, url: "/documents/#{document_id}/download", decode_body: false)

    if response.status == 200 do
      content_type = response |> Req.Response.get_header("content-type") |> List.first()
      {:ok, response.body, content_type || "application/octet-stream"}
    else
      {:error, response}
    end
  end

  # `:none` when the team has no profile image in D4H.
  def fetch_team_image(context) do
    case D4H.fetch_team_image_document(context) do
      {:ok, nil} -> :none
      {:ok, document} -> download_document(context, document.d4h_document_id, "team.png")
      error -> error
    end
  end

  @doc """
  The team's record: `{:ok, D4H.Team}`, `{:error, D4H.Error}` when D4H refuses, or
  `{:error, Req.TransportError}` when it doesn't answer.
  """
  def fetch_team(context) do
    d4h_team_id = Req.Request.get_private(context, :d4h_team_id)

    case Req.get(context, url: "/teams/#{d4h_team_id}") do
      {:ok, %{status: 200} = response} -> {:ok, D4H.Team.build(response.body)}
      {:ok, response} -> {:error, D4H.Error.exception(response)}
      {:error, exception} -> {:error, exception}
    end
  end

  @doc """
  Changes the team's own field values (#1056 step 5): `attrs` has only `custom_values`,
  as a member's Change fields sends them. `{:ok, %D4H.Team{}}`. Records takes nothing
  else on the team; D4H's PATCH /teams/{id} is untried beyond its custom fields.
  """
  def update_team(context, %{"custom_values" => _values} = attrs) do
    d4h_team_id = Req.Request.get_private(context, :d4h_team_id)
    json = put_custom_values(%{}, attrs)
    write(context, :patch, "/teams/#{d4h_team_id}", json, &D4H.Team.build/1)
  end

  def fetch_team_members(context) do
    context
    |> fetch_all("/members", &D4H.Member.build/1)
    |> Enum.sort(&(&1.name < &2.name))
  end

  def reduce_attendances(context, acc, fun) do
    reduce_pages(context, "/attendance", &D4H.AttendanceInfo.build/1, acc, fun)
  end

  def reduce_activities(context, tag_index, kind, acc, fun) do
    reduce_pages(context, "/#{kind}", &D4H.Activity.build(&1, tag_index), acc, fun)
  end

  @doc """
  One activity, as `{:ok, D4H.Activity}`, or `{:error, D4H.Error}` when D4H refuses the
  key or has no such activity (#33).
  """
  def fetch_activity(context, activity_id, "event"),
    do: get_activity(context, "/events/#{activity_id}")

  def fetch_activity(context, activity_id, "incident"),
    do: get_activity(context, "/incidents/#{activity_id}")

  def fetch_activity(context, activity_id, "exercise"),
    do: get_activity(context, "/exercises/#{activity_id}")

  defp get_activity(context, url) do
    case Req.get!(context, url: url) do
      %{status: 200, body: body} when is_map(body) -> {:ok, D4H.Activity.build(body)}
      response -> {:error, D4H.Error.exception(response)}
    end
  end

  @doc """
  The activity's attendance, sorted by name, or `{:error, D4H.Error}` (#33). One page,
  sized past any activity's attendance; D4H's spec gives no default size.
  """
  def fetch_activity_attendance(context, activity_id, team_members) do
    response =
      Req.get!(context, url: "/attendance", params: [activity_id: activity_id, size: 1000])

    case response do
      %{status: 200, body: %{"results" => results}} when is_list(results) ->
        {:ok,
         results
         |> Enum.map(&D4H.Attendance.build(&1, team_members))
         |> Enum.sort(&(&1.member.name < &2.member.name))}

      response ->
        {:error, D4H.Error.exception(response)}
    end
  end

  def fetch_qualifications(context) do
    fetch_all(context, "/member-qualifications", &D4H.Qualification.build/1)
  end

  def reduce_qualification_awards(context, acc, fun) do
    reduce_pages(
      context,
      "/member-qualification-awards",
      &D4H.QualificationAward.build/1,
      acc,
      fun
    )
  end

  @doc "A member's awards in D4H now, read before a certificate's award is sent (#493)."
  def fetch_member_awards(context, d4h_member_id) do
    context
    |> reduce_pages(
      "/member-qualification-awards",
      &D4H.QualificationAward.build/1,
      [],
      &[&1 | &2],
      member_id: d4h_member_id
    )
    |> Enum.reverse()
    |> Enum.concat()
  end

  def fetch_groups(context) do
    fetch_all(context, "/member-groups", &D4H.Group.build/1)
  end

  def reduce_group_memberships(context, acc, fun) do
    reduce_pages(context, "/member-group-memberships", &D4H.GroupMembership.build/1, acc, fun)
  end

  def fetch_tags(context) do
    fetch_all(context, "/tags", &D4H.Tag.build/1)
  end

  @doc """
  The team's custom fields and its organisation's (#681), archived ones too, for the
  targets SAR Duty copies. D4H and SAR Duty Records both serve them.
  """
  def fetch_custom_fields(context) do
    context
    |> fetch_all("/custom-fields", &D4H.CustomField.build/1)
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  The resource bundles that group the team's custom fields and its organisation's
  (#872), for the targets SAR Duty copies. D4H and SAR Duty Records both serve them.
  """
  def fetch_resource_bundles(context) do
    context
    |> fetch_all("/resource-bundles", &D4H.ResourceBundle.build/1)
    |> Enum.reject(&is_nil/1)
  end

  # The team names its own places, so its organization's bookmarks are left out (#614).
  @location_bookmarks [exclude_org_data: true]

  @doc "The team's own location bookmarks (#614), archived ones too."
  def fetch_location_bookmarks(context) do
    fetch_all(context, "/location-bookmarks", &D4H.LocationBookmark.build/1, @location_bookmarks)
  end

  @doc "The params that leave out the organization's bookmarks, for the sync's list head."
  def location_bookmark_params, do: @location_bookmarks

  @doc """
  Every equipment item, with its kind and location titles (#271) and its costs (#950).
  D4H answers 403 for a team without its equipment module, which raises D4H.Error like
  any failure.
  """
  def fetch_equipment_items(context) do
    kinds = fetch_all(context, "/equipment-kinds", & &1)
    places = fetch_all(context, "/equipment-locations", &D4H.EquipmentPlace.build/1)
    fetch_items(context, kinds, places)
  end

  @doc """
  The items as fetch_equipment_items/1 reads them, with the team's brands, models,
  kinds, places, and retired reasons (#1149), each with its D4H id, including those no
  item has.
  """
  def fetch_equipment(context) do
    kinds = fetch_all(context, "/equipment-kinds", & &1)
    places = fetch_all(context, "/equipment-locations", &D4H.EquipmentPlace.build/1)

    %{
      items: fetch_items(context, kinds, places),
      kinds: Enum.map(kinds, &D4H.EquipmentKind.build/1),
      places: places,
      brands: fetch_all(context, "/equipment-brands", &D4H.EquipmentBrand.build/1),
      models: fetch_all(context, "/equipment-models", &D4H.EquipmentModel.build/1),
      retired_reasons:
        fetch_all(context, "/equipment-retired-reasons", &D4H.EquipmentRetiredReason.build/1)
    }
  end

  defp fetch_items(context, kinds, places) do
    kinds = Map.new(kinds, &D4H.EquipmentItem.build_kind/1)
    locations = Map.new(places, &{&1.d4h_location_id, &1.title})
    fetch_all(context, "/equipment", &D4H.EquipmentItem.build(&1, kinds, locations))
  end

  def fetch_equipment_usages(context),
    do: fetch_all(context, "/equipment-usages", &D4H.EquipmentUsage.build/1)

  @doc """
  Every note on the team's whiteboard (#515), archived ones and the organization's too,
  the newest first: `{:ok, notes}`, or `:off` when D4H answers 403 because the team has
  the module off. Any other failure raises D4H.Error, as for the other lists.
  """
  def fetch_whiteboard_notes(context) do
    notes =
      context
      |> reduce_pages("/whiteboard", &D4H.WhiteboardNote.build/1, [], &[&1 | &2],
        sort: "createdAt",
        order: "desc"
      )
      |> Enum.reverse()
      |> Enum.concat()

    {:ok, notes}
  rescue
    error in D4H.Error -> if error.status == 403, do: :off, else: reraise(error, __STACKTRACE__)
  end

  @doc """
  The team's health and safety reports (#841), approved or not: `{:ok, reports}`, or
  `:off` when D4H answers 403 because the team has the module off. Any other failure
  raises D4H.Error, as for the other lists.
  """
  def fetch_safety_reports(context),
    do: fetch_module(context, "/health-safety-reports", &D4H.SafetyReport.build/1)

  @doc "The organization's health and safety categories (#841), answered as fetch_safety_reports/1."
  def fetch_safety_report_categories(context),
    do: fetch_module(context, "/health-safety-categories", &D4H.SafetyReportCategory.build/1)

  @doc "The organization's health and safety severities (#841), answered as fetch_safety_reports/1."
  def fetch_safety_report_severities(context),
    do: fetch_module(context, "/health-safety-severities", &D4H.SafetyReportSeverity.build/1)

  @doc """
  Every photo and PDF on the team's health and safety reports (#841): those an accept
  sent and those added in D4H. The team key reads RESTRICTED ones too. `{:ok,
  documents}`, or `:off` as for fetch_safety_reports/1.
  """
  def fetch_safety_report_documents(context),
    do:
      fetch_module(context, "/documents", &D4H.Document.build/1,
        target_resource_type: "HealthSafetyReport"
      )

  @doc """
  The team's equipment repairs (#1258), completed or not, answered as
  fetch_safety_reports/1. SAR Duty Records has no repairs.
  """
  def fetch_repairs(context), do: fetch_module(context, "/repairs", &D4H.Repair.build/1)

  @doc "Every file on the team's repairs (#1258), answered as fetch_safety_reports/1."
  def fetch_repair_documents(context),
    do: fetch_module(context, "/documents", &D4H.Document.build/1, target_resource_type: "Repair")

  @doc """
  The team's off call times (#1267), and its on call times, that end after `now`:
  `{:ok, duties}`, `:off` when D4H says the team has the module off, or `{:refused, error}`
  for any other 403, a key without the right. Any other failure raises D4H.Error, as for
  the other lists. D4H can leave behind a time with no length, which is left out.
  """
  def fetch_duties(context, now), do: fetch_duties_where(context, now, [])

  @doc """
  One member's, answered as fetch_duties/2. A person's save can be waiting for it, so it
  asks once: with D4H down the save goes ahead, and the next sync sends it.
  """
  def fetch_member_duties(context, d4h_member_id, now) do
    answer =
      context |> Req.merge(retry: false) |> fetch_duties_where(now, member_id: d4h_member_id)

    # Were D4H to ignore the filter, another member's times must not become this one's.
    with {:ok, duties} <- answer,
         do: {:ok, Enum.filter(duties, &(&1.d4h_member_id == d4h_member_id))}
  end

  defp fetch_duties_where(context, now, params) do
    duties_answer(fn ->
      context
      |> fetch_all("/duties", &D4H.Duty.build/1, [after: iso(now)] ++ params)
      |> Enum.filter(&DateTime.after?(&1.ends_at, &1.starts_at))
    end)
  end

  @doc "The head of the team's duties, `{:ok, head}`, or answered as fetch_duties/2."
  def fetch_duties_head(context),
    do: duties_answer(fn -> fetch_list_head(context, "/duties") end)

  # The first 403 has D4H's own words for a module the team has off (#1267, tested
  # 2026-12). Its other 403s are about the key.
  defp duties_answer(fetch) do
    {:ok, fetch.()}
  rescue
    error in D4H.Error ->
      cond do
        error.status != 403 -> reraise(error, __STACKTRACE__)
        error.message =~ "The required modules are not enabled" -> :off
        true -> {:refused, error}
      end
  end

  defp fetch_module(context, url, build, params \\ []) do
    {:ok, fetch_all(context, url, build, params)}
  rescue
    error in D4H.Error -> if error.status == 403, do: :off, else: reraise(error, __STACKTRACE__)
  end

  defp fetch_all(context, url, build, params \\ []) do
    context
    |> reduce_pages(url, build, [], &[&1 | &2], params)
    |> Enum.reverse()
    |> Enum.concat()
  end

  @page_size 1000

  # Pages fetched at once. D4H sent no rate-limit headers, and 4 at a time took a full
  # attendance list from 35 s to 15 s with no errors (#163).
  @concurrency 4

  # Calls `fun` with each page of built rows, in order, then raises unless the rows add
  # up to D4H's totalSize. The refresh deletes whatever D4H didn't return, so a short
  # fetch must never look like a finished one. Page 0 gives the total; the rest are
  # fetched 4 at a time, while `fun` runs here.
  defp reduce_pages(context, url, build, acc, fun, params \\ []) do
    request = %{context: context, url: url, params: params}
    first = fetch_page!(request, 0)
    rest = D4H.Page.count(first, @page_size) - 1

    pages =
      1..rest//1
      |> Task.async_stream(&fetch_page(request, &1),
        max_concurrency: @concurrency,
        timeout: :timer.minutes(2)
      )
      |> Stream.map(fn {:ok, result} -> page!(result) end)

    {acc, fetched_count} =
      [first]
      |> Stream.concat(pages)
      |> Enum.reduce({acc, 0}, fn page, {acc, count} ->
        rows = Enum.map(page.results, build)
        {fun.(rows, acc), count + length(page.results)}
      end)

    if D4H.Page.check(first, fetched_count) == :short do
      raise D4H.Error, "D4H returned #{fetched_count} of #{first.total_size} records from #{url}."
    end

    acc
  end

  defp fetch_page!(request, page_number), do: request |> fetch_page(page_number) |> page!()

  # Returns rather than raises, so an error in a task reaches the caller as D4H.Error.
  defp fetch_page(request, page_number, size \\ @page_size) do
    params = [page: page_number, size: size] ++ request.params
    response = Req.get!(request.context, url: request.url, params: params)

    case response.status do
      200 ->
        case D4H.Page.build(response.body) do
          {:ok, page} -> {:ok, page}
          _not_a_page -> {:error, not_a_page(request.url)}
        end

      _status ->
        {:error, D4H.Error.exception(response)}
    end
  end

  # A 200 that isn't a page may be a list's rows, which can hold a safety report's
  # words (#841), so the error names the list and never the answer.
  defp not_a_page(url),
    do: %D4H.Error{
      status: 200,
      message: "D4H answered #{url} with something that isn't a page (200)"
    }

  defp page!({:ok, page}), do: page
  defp page!({:error, error}), do: raise(error)

  # Finding what changed, for the sync every 10 minutes (#163). Every list sorts by
  # updatedAt, so its newest row and its total tell whether anything changed since the
  # last look.

  @doc """
  A list's total and its newest change, as `%{total_size: n, newest_updated_at: dt}`,
  from one row sorted by `updatedAt`. `newest_updated_at` is nil for an empty list.
  """
  def fetch_list_head(context, url, params \\ []) do
    request = %{context: context, url: url, params: [sort: "updatedAt", order: "desc"] ++ params}
    page = request |> fetch_page(0, 1) |> page!()

    newest =
      case page.results do
        # Not truncated: Records can make two changes within a second, and they must
        # still look different.
        [row | _] -> D4H.Parse.precise_datetime(row["updatedAt"])
        [] -> nil
      end

    %{total_size: page.total_size, newest_updated_at: newest}
  end

  @doc "How many attendance rows start in `[starts_after, starts_before)`."
  def fetch_attendance_count(context, starts_after, starts_before) do
    params = [starts_after: iso(starts_after), starts_before: iso(starts_before)]
    request = %{context: context, url: "/attendance", params: params}
    page = request |> fetch_page(0, 1) |> page!()
    page.total_size
  end

  @doc "Every attendance row that starts in `[starts_after, starts_before)`, in pages."
  def reduce_attendances_between(context, starts_after, starts_before, acc, fun) do
    params = [starts_after: iso(starts_after), starts_before: iso(starts_before)]
    reduce_pages(context, "/attendance", &D4H.AttendanceInfo.build/1, acc, fun, params)
  end

  @doc """
  Activities of one kind that start at or after `starts_after`, in pages.
  """
  def reduce_activities_starting_after(context, tag_index, kind, starts_after, acc, fun) do
    build = &D4H.Activity.build(&1, tag_index)
    params = [starts_after: iso(starts_after)]
    reduce_pages(context, "/#{kind}", build, acc, fun, params)
  end

  @doc "Activities of one kind changed after `updated_after`, in pages."
  def reduce_activities_updated_after(context, tag_index, kind, updated_after, acc, fun) do
    build = &D4H.Activity.build(&1, tag_index)
    params = [updated_after: iso(updated_after)]
    reduce_pages(context, "/#{kind}", build, acc, fun, params)
  end

  @doc """
  D4H ids of every activity of one kind D4H lists, which leaves out deleted ones. The
  sync compares them to find deletes: D4H's `deleted=true` list comes back empty for a
  service account's key (tested 2026-10-07), though a person's key sees it.
  """
  def fetch_activity_ids(context, kind) do
    context
    |> reduce_pages("/#{kind}", & &1["id"], [], &[&1 | &2])
    |> Enum.concat()
  end

  @doc """
  Attendance rows changed at or after `since`, newest first. D4H's attendance has no
  `updated_after`, so this pages by `updatedAt` descending and stops at the first row
  older than `since`.
  """
  def fetch_attendances_changed_since(context, since) do
    request = %{context: context, url: "/attendance", params: [sort: "updatedAt", order: "desc"]}
    fetch_changed_pages(request, since, 0, [])
  end

  defp fetch_changed_pages(request, since, page_number, acc) do
    page = request |> fetch_page(page_number) |> page!()
    rows = Enum.map(page.results, &D4H.AttendanceInfo.build/1)
    {newer, older} = Enum.split_while(rows, &(DateTime.compare(&1.updated_at, since) != :lt))
    acc = acc ++ newer

    if older != [] or page.results == [] or (page_number + 1) * @page_size >= page.total_size,
      do: acc,
      else: fetch_changed_pages(request, since, page_number + 1, acc)
  end

  # Only App.Operation.ApplyChangeSet calls the writes below: add_group_member,
  # remove_group_membership, set_attendance, create_attendance, and the equipment
  # usage writes (#174).
  #
  # The two group writes return D4H.Error instead of raising, so one failed change
  # doesn't stop the rest. Neither is retried: a person is watching and can apply
  # again, and a retried POST could add someone twice.
  def add_group_member(context, d4h_group_id, d4h_member_id) do
    request = [
      method: :post,
      url: "/member-group-memberships",
      json: %{groupId: d4h_group_id, memberId: d4h_member_id},
      retry: false
    ]

    case Req.request(context, request) do
      {:ok, %{status: status} = response} when status in 200..299 ->
        {:ok, D4H.GroupMembership.build(response.body)}

      result ->
        {:error, write_error(result)}
    end
  end

  # A membership D4H has already deleted counts as removed.
  def remove_group_membership(context, d4h_group_membership_id) do
    request = [
      method: :delete,
      url: "/member-group-memberships/#{d4h_group_membership_id}",
      retry: false
    ]

    case Req.request(context, request) do
      {:ok, %{status: status}} when status in 200..299 or status == 404 -> :ok
      result -> {:error, write_error(result)}
    end
  end

  defp write_error({:ok, response}), do: D4H.Error.exception(response)

  defp write_error({:error, exception}),
    do: exception |> Exception.message() |> D4H.Error.exception()

  # Taking attendance at the door (#139) reads an activity's attendance fresh before it
  # writes. D4H accepts a second POST for a member who already has a row and counts
  # their hours twice, so a write must know what is there now. None of these retry.

  @doc "Whether D4H has published the activity now, as `{:ok, boolean}`."
  def fetch_activity_published(context, d4h_activity_id, kind)
      when kind in ["event", "exercise", "incident"] do
    case Req.request(context, method: :get, url: "/#{kind}s/#{d4h_activity_id}", retry: false) do
      {:ok, %{status: 200, body: %{"published" => published}}} -> {:ok, published == true}
      result -> {:error, write_error(result)}
    end
  end

  @doc "The D4H ids of the activity's tags now, as `{:ok, ids}` (#162)."
  def fetch_activity_tag_ids(context, d4h_activity_id, kind) do
    with {:ok, %{tag_ids: ids}} <- fetch_activity_tags(context, d4h_activity_id, kind),
         do: {:ok, ids}
  end

  @doc """
  The activity's tag ids now, and whether it's published, as
  `{:ok, %{tag_ids: ids, published?: boolean}}`. D4H refuses tags on a published activity
  (#358).
  """
  def fetch_activity_tags(context, d4h_activity_id, kind)
      when kind in ["event", "exercise", "incident"] do
    case Req.request(context, method: :get, url: "/#{kind}s/#{d4h_activity_id}", retry: false) do
      {:ok, %{status: 200, body: %{} = body}} ->
        ids = (body["tags"] || []) |> Enum.map(&D4H.Parse.tag_id/1) |> Enum.reject(&is_nil/1)

        {:ok, %{tag_ids: ids, published?: body["published"] == true}}

      result ->
        {:error, write_error(result)}
    end
  end

  @doc "Every attendance row on the activity now, as `D4H.AttendanceInfo` structs."
  def fetch_attendance_infos(context, d4h_activity_id) do
    request = [
      method: :get,
      url: "/attendance",
      params: [activity_id: d4h_activity_id, size: 1000],
      retry: false
    ]

    with {:ok, %{status: 200, body: body} = response} <- Req.request(context, request),
         {:ok, page} <- D4H.Page.build(body),
         true <- length(page.results) == page.total_size || {:short, response} do
      {:ok, Enum.map(page.results, &D4H.AttendanceInfo.build/1)}
    else
      {:short, response} -> {:error, D4H.Error.exception(response)}
      :error -> {:error, D4H.Error.exception("D4H sent no attendance list.")}
      result -> {:error, write_error(result)}
    end
  end

  @doc "Every equipment usage on the activity now, as `D4H.EquipmentUsage` structs."
  def fetch_activity_equipment_usages(context, d4h_activity_id) do
    request = [
      method: :get,
      url: "/equipment-usages",
      params: [activity_id: d4h_activity_id, size: 1000],
      retry: false
    ]

    with {:ok, %{status: 200, body: body} = response} <- Req.request(context, request),
         {:ok, page} <- D4H.Page.build(body),
         true <- length(page.results) == page.total_size || {:short, response} do
      {:ok, Enum.map(page.results, &D4H.EquipmentUsage.build/1)}
    else
      {:short, response} -> {:error, D4H.Error.exception(response)}
      :error -> {:error, D4H.Error.exception("D4H sent no equipment usage list.")}
      result -> {:error, write_error(result)}
    end
  end

  @doc """
  Adds an item to an activity's equipment. `minutes` goes as the usage's duration, which
  D4H takes only for equipment, and `km` as its distance, only for a vehicle. D4H holds
  distance in meters. Nil sends none.
  """
  def create_equipment_usage(context, d4h_activity_id, d4h_equipment_id, minutes, km \\ nil) do
    json =
      %{activityId: d4h_activity_id, equipmentId: d4h_equipment_id}
      |> then(&if(minutes, do: Map.put(&1, :duration, minutes), else: &1))
      |> then(&if(km, do: Map.put(&1, :distance, D4H.EquipmentUsage.meters(km)), else: &1))

    write(context, :post, "/equipment-usages", json, &D4H.EquipmentUsage.build/1)
  end

  @doc """
  Changes an item's use on an activity (#876): `minutes` as the usage's duration, for
  equipment, or `km` as its distance, for a vehicle, in meters. D4H takes either on any
  item, so send only the one the item counts.
  """
  def update_equipment_usage(context, d4h_equipment_usage_id, minutes, km) do
    json =
      %{}
      |> then(&if(minutes, do: Map.put(&1, :duration, minutes), else: &1))
      |> then(&if(km, do: Map.put(&1, :distance, D4H.EquipmentUsage.meters(km)), else: &1))

    url = "/equipment-usages/#{d4h_equipment_usage_id}"
    write(context, :patch, url, json, &D4H.EquipmentUsage.build/1)
  end

  @doc "Removes an item from an activity's equipment. A usage D4H has already deleted counts."
  def delete_equipment_usage(context, d4h_equipment_usage_id) do
    request = [method: :delete, url: "/equipment-usages/#{d4h_equipment_usage_id}", retry: false]

    case Req.request(context, request) do
      {:ok, %{status: status}} when status in 200..299 or status == 404 -> :ok
      result -> {:error, write_error(result)}
    end
  end

  @doc """
  Marks an existing attendance row attending, with times, or absent. Attending without
  times keeps the row's times.
  """
  def set_attendance(context, d4h_attendance_id, "ATTENDING", nil, nil) do
    json = %{status: "ATTENDING"}
    write_attendance(context, :patch, "/attendance/#{d4h_attendance_id}", json)
  end

  def set_attendance(context, d4h_attendance_id, "ATTENDING", starts_at, ends_at) do
    json = %{status: "ATTENDING", startsAt: iso(starts_at), endsAt: iso(ends_at)}
    write_attendance(context, :patch, "/attendance/#{d4h_attendance_id}", json)
  end

  def set_attendance(context, d4h_attendance_id, "ABSENT", _starts_at, _ends_at),
    do: write_attendance(context, :patch, "/attendance/#{d4h_attendance_id}", %{status: "ABSENT"})

  @doc """
  Adds a row for a member D4H has no row for: "ATTENDING" for a walk-in, or "REQUESTED"
  to add them as No reply (#162, #564).
  """
  def create_attendance(
        context,
        d4h_activity_id,
        d4h_member_id,
        starts_at,
        ends_at,
        status \\ "ATTENDING"
      )
      when status in ["ATTENDING", "REQUESTED"] do
    json = %{
      activityId: d4h_activity_id,
      memberId: d4h_member_id,
      status: status,
      startsAt: iso(starts_at),
      endsAt: iso(ends_at)
    }

    write_attendance(context, :post, "/attendance", json)
  end

  @doc "Deletes an attendance row (#341). A row D4H has already deleted counts."
  def delete_attendance(context, d4h_attendance_id) do
    request = [method: :delete, url: "/attendance/#{d4h_attendance_id}", retry: false]

    case Req.request(context, request) do
      {:ok, %{status: status}} when status in 200..299 or status == 404 -> :ok
      result -> {:error, write_error(result)}
    end
  end

  defp write_attendance(context, method, url, json) do
    case Req.request(context, method: method, url: url, json: json, retry: false) do
      {:ok, %{status: status} = response} when status in 200..299 ->
        {:ok, D4H.AttendanceInfo.build(response.body)}

      result ->
        {:error, write_error(result)}
    end
  end

  # Editing records (docs/records.md). ApplyChangeSet calls these for a change set of
  # source :edit, and activities for chores too. `attrs` have SAR Duty's names, with
  # string keys and times as ISO 8601 strings, as change set rows store them; only the
  # keys given are sent. Some are Records' own, and D4H would refuse them.

  @member_fields %{
    "name" => "name",
    "ref_id" => "ref",
    "position" => "position",
    "email" => "email",
    "address" => "deprecatedAddress",
    "status" => "status",
    "joined_at" => "startsAt",
    # Only Records takes this. D4H sets access in its web app.
    "permission" => "permission"
  }

  @doc "Adds a member. POST /members is Records' own; D4H adds members in its web app."
  def create_member(context, attrs),
    do: write(context, :post, "/members", member_json(attrs), &D4H.Member.build/1)

  def update_member(context, d4h_member_id, attrs),
    do:
      write(context, :patch, "/members/#{d4h_member_id}", member_json(attrs), &D4H.Member.build/1)

  @doc "Marks a member as left on the day `left_at` starts, as D4H's retire does."
  def retire_member(context, d4h_member_id, left_at) do
    json = %{date: D4H.Parse.day_text(left_at), direction: "RETIRE"}
    write(context, :patch, "/members/#{d4h_member_id}/retire", json, &D4H.Member.build/1)
  end

  def rejoin_member(context, d4h_member_id) do
    json = %{direction: "UNRETIRE"}
    write(context, :patch, "/members/#{d4h_member_id}/retire", json, &D4H.Member.build/1)
  end

  @activity_fields %{
    "title" => "referenceDescription",
    "description" => "description",
    "tracking_number" => "trackingNumber",
    "started_at" => "startsAt",
    "finished_at" => "endsAt",
    # D4H's own: false keeps D4H from adding every member's attendance, and the
    # activity to the team alone (#341). Records ignores them.
    "full_team" => "fullTeam",
    "shared" => "shared"
  }

  @doc """
  Adds an activity of `kind` ("event", "exercise", or "incident"), then sets its tags and
  published flag when `attrs` name them.
  """
  def create_activity(context, kind, attrs) when kind in ["event", "exercise", "incident"] do
    with {:ok, activity} <-
           write(
             context,
             :post,
             "/#{kind}s",
             attrs |> Map.put_new("tracking_number", nil) |> activity_json(),
             &D4H.Activity.build/1
           ) do
      # The activity exists now, so this answers with it whatever its tags and published
      # flag do: a failed create would be tried again and make a second one.
      case finish_activity(context, kind, activity.d4h_activity_id, attrs) do
        {:ok, finished} ->
          {:ok, finished}

        {:error, error} ->
          Logger.warning(
            "Activity #{activity.d4h_activity_id} added without its tags or published flag: #{Exception.message(error)}"
          )

          {:ok, activity}
      end
    end
  end

  @doc """
  Changes an activity, then its tags and published flag when `attrs` name them. With no
  details to change there is no PATCH, since D4H locks a published activity.
  """
  def update_activity(context, kind, d4h_activity_id, attrs)
      when kind in ["event", "exercise", "incident"] do
    url = "/#{kind}s/#{d4h_activity_id}"
    json = activity_json(attrs)

    with {:ok, _activity} <-
           if(json == %{},
             do: {:ok, nil},
             else: write(context, :patch, url, json, &D4H.Activity.build/1)
           ) do
      finish_activity(context, kind, d4h_activity_id, attrs)
    end
  end

  @doc "Deletes an activity. DELETE is Records' own; D4H has no delete in its API."
  def delete_activity(context, kind, d4h_activity_id)
      when kind in ["event", "exercise", "incident"],
      do:
        write(context, :delete, "/#{kind}s/#{d4h_activity_id}", nil, fn _body ->
          d4h_activity_id
        end)

  defp finish_activity(context, kind, d4h_activity_id, attrs) do
    url = "/#{kind}s/#{d4h_activity_id}"
    build = &D4H.Activity.build/1

    with {:ok, activity} <-
           maybe_write(
             attrs,
             "tag_ids",
             &write(context, :post, url <> "/tags", %{tagIds: &1}, build)
           ),
         {:ok, activity} <-
           maybe_write(
             attrs,
             "published",
             &write(context, :post, url <> "/publish", %{published: &1}, build),
             activity
           ) do
      {:ok, activity || %D4H.Activity{d4h_activity_id: d4h_activity_id}}
    end
  end

  @doc """
  Sets an activity's tags to `tag_ids` (#162), answering `{:ok, d4h_activity_id}`. D4H
  replaces the whole list, so pass every tag it keeps, and each id once: a repeated id
  gets a 404.
  """
  def set_activity_tags(context, kind, d4h_activity_id, tag_ids)
      when kind in ["event", "exercise", "incident"] do
    url = "/#{kind}s/#{d4h_activity_id}/tags"
    write(context, :post, url, %{tagIds: tag_ids}, fn _body -> d4h_activity_id end)
  end

  @doc """
  Publishes an activity, or makes it a draft again with `false` (#341). D4H locks a
  published activity's attendance, so a change to it goes between the two.
  """
  def publish_activity(context, kind, d4h_activity_id, published)
      when kind in ["event", "exercise", "incident"] and is_boolean(published) do
    url = "/#{kind}s/#{d4h_activity_id}/publish"
    write(context, :post, url, %{published: published}, fn _body -> d4h_activity_id end)
  end

  defp maybe_write(attrs, key, write, previous \\ nil) do
    if Map.has_key?(attrs, key), do: write.(attrs[key]), else: {:ok, previous}
  end

  def create_qualification(context, title),
    do:
      write(context, :post, "/member-qualifications", %{title: title}, &D4H.Qualification.build/1)

  def update_qualification(context, d4h_qualification_id, title) do
    url = "/member-qualifications/#{d4h_qualification_id}"
    write(context, :patch, url, %{title: title}, &D4H.Qualification.build/1)
  end

  @doc "Deletes a qualification and its awards. DELETE is Records' own, not D4H's."
  def delete_qualification(context, d4h_qualification_id) do
    url = "/member-qualifications/#{d4h_qualification_id}"
    write(context, :delete, url, nil, fn _body -> d4h_qualification_id end)
  end

  @doc """
  Awards a qualification from the day `starts_at` starts to the day `ends_at` starts, nil
  for no expiry.
  """
  def award_qualification(context, d4h_qualification_id, d4h_member_id, starts_at, ends_at) do
    json = %{
      qualificationId: d4h_qualification_id,
      memberId: d4h_member_id,
      startsAt: D4H.Parse.day_text(starts_at),
      endsAt: D4H.Parse.day_text(ends_at)
    }

    write(context, :post, "/member-qualification-awards", json, &D4H.QualificationAward.build/1)
  end

  @doc """
  Attaches a certificate to an award (#493): `file` is `%{title:, bytes:, filename:,
  content_type:}`. Only the team's admins see it in D4H. `{:ok, %D4H.Document{}}`.
  """
  def upload_document(context, d4h_award_id, file) do
    form = [
      title: file.title,
      targetResourceType: "MemberQualificationAward",
      targetResourceId: to_string(d4h_award_id),
      restricted: "RESTRICTED",
      file: {file.bytes, filename: file.filename, content_type: file.content_type}
    ]

    write(context, :post, "/documents", {:form, form}, &D4H.Document.build/1)
  end

  @doc "Removes an award. DELETE is Records' own, not D4H's."
  def remove_award(context, d4h_award_id) do
    url = "/member-qualification-awards/#{d4h_award_id}"
    write(context, :delete, url, nil, fn _body -> d4h_award_id end)
  end

  def create_group(context, title),
    do: write(context, :post, "/member-groups", %{title: title}, &D4H.Group.build/1)

  def update_group(context, d4h_group_id, title),
    do:
      write(
        context,
        :patch,
        "/member-groups/#{d4h_group_id}",
        %{title: title},
        &D4H.Group.build/1
      )

  def delete_group(context, d4h_group_id),
    do:
      write(context, :delete, "/member-groups/#{d4h_group_id}", nil, fn _body -> d4h_group_id end)

  @doc """
  Adds a location bookmark (#614). `attrs` has string keys: `title`, `place`, the
  address as one line, and `location`, "lat,lng" or nil for no pin. Writes are Records'
  own: D4H's API only reads bookmarks.
  """
  def create_location_bookmark(context, attrs),
    do:
      write(
        context,
        :post,
        "/location-bookmarks",
        location_bookmark_json(attrs),
        &D4H.LocationBookmark.build/1
      )

  @doc "Changes the bookmark's title, address, and pin. Records' own."
  def update_location_bookmark(context, d4h_location_bookmark_id, attrs) do
    url = "/location-bookmarks/#{d4h_location_bookmark_id}"
    write(context, :patch, url, location_bookmark_json(attrs), &D4H.LocationBookmark.build/1)
  end

  @doc "Deletes a bookmark. Records' own. Activities keep their address and pin."
  def delete_location_bookmark(context, d4h_location_bookmark_id) do
    url = "/location-bookmarks/#{d4h_location_bookmark_id}"
    write(context, :delete, url, nil, fn _body -> d4h_location_bookmark_id end)
  end

  # The address is one line, as an activity's place is.
  defp location_bookmark_json(attrs) do
    location =
      case Coordinate.build(attrs["location"]) do
        {lat, lng} -> %{latitude: lat, longitude: lng}
        nil -> nil
      end

    %{
      title: attrs["title"],
      address: %{street: attrs["place"] || "", town: "", region: "", country: ""},
      location: location
    }
  end

  @doc """
  Puts a member off call (`:off`), or back on call (`:on`), from `starts_at` to `ends_at`
  (#1267). D4H joins off call times that touch and gives them new ids, and on call time
  ends or splits the off call time under it, so what it answers, at most one duty and
  often nothing, does not say what the member has now. Read their list again after.
  """
  def add_duty_period(context, type, d4h_member_id, starts_at, ends_at)
      when type in [:off, :on] do
    json = %{
      "type" => if(type == :off, do: "OFF", else: "ON"),
      "memberId" => d4h_member_id,
      "startsAt" => iso(starts_at),
      "endsAt" => iso(ends_at)
    }

    write(context, :post, "/duties/add-duty-period", json, fn _duty -> :ok end)
  end

  @doc """
  Posts a note to the team's whiteboard (#515). `attrs` has string keys: `text`, `url`
  (nil for none), `important`, and `archived_at` (a DateTime or ISO 8601 time).
  """
  def create_whiteboard_note(context, attrs) do
    json =
      attrs
      |> whiteboard_json()
      |> Map.reject(fn {key, value} -> key == :url and is_nil(value) end)

    write(context, :post, "/whiteboard", json, &D4H.WhiteboardNote.build/1)
  end

  @doc "Changes the fields `attrs` names. Archiving sends `archived_at` alone."
  def update_whiteboard_note(context, d4h_whiteboard_note_id, attrs) do
    url = "/whiteboard/#{d4h_whiteboard_note_id}"
    write(context, :patch, url, whiteboard_json(attrs), &D4H.WhiteboardNote.build/1)
  end

  @doc "Deletes a note for good. One D4H has already deleted counts as deleted."
  def delete_whiteboard_note(context, d4h_whiteboard_note_id) do
    request = [method: :delete, url: "/whiteboard/#{d4h_whiteboard_note_id}", retry: false]

    case Req.request(context, request) do
      {:ok, %{status: status}} when status in 200..299 or status == 404 ->
        {:ok, d4h_whiteboard_note_id}

      result ->
        {:error, write_error(result)}
    end
  end

  @doc """
  Writes a health and safety report (#841), not approved. `attrs` has string keys:
  `d4h_category_id` and `d4h_severity_id` (both required), `starts_at` (ISO 8601),
  `description`, `cause`, `measures`, `place` (the address as one line), `location`
  ("lat,lng" or nil), and the activity as `target_kind` ("incident", "exercise", or
  "event") with `d4h_activity_id`, and `custom_values`, the report fields' answers by
  D4H field id. D4H keeps the texts as sent, so they go as plain text. `{:ok,
  %D4H.SafetyReport{}}`.
  """
  def create_safety_report(context, attrs),
    do:
      write(
        context,
        :post,
        "/health-safety-reports",
        safety_report_json(attrs),
        &D4H.SafetyReport.build/1
      )

  @doc """
  Changes a report with the fields `attrs` names, as create_safety_report/2's. D4H
  refuses a change to an approved report (live test 6), so unapprove it first. A nil
  `location` takes the pin off: Records takes null, and D4H refuses it but takes 0,0,
  which D4H.SafetyReport reads as no pin (live test 9).
  """
  def update_safety_report(context, d4h_safety_report_id, attrs) do
    url = "/health-safety-reports/#{d4h_safety_report_id}"

    json = safety_report_json(attrs)

    json =
      case attrs do
        %{"location" => nil} -> Map.put(json, :location, no_pin(context))
        _attrs -> json
      end

    write(context, :patch, url, json, &D4H.SafetyReport.build/1)
  end

  defp no_pin(context) do
    case Req.Request.get_private(context, :write_service) do
      :records -> nil
      :d4h -> %{lat: 0, lng: 0}
    end
  end

  @doc """
  Approves a report, or takes the approval back with `false`. D4H answers 409 when a
  mandatory report field is empty (live test 3).
  """
  def approve_safety_report(context, d4h_safety_report_id, approved)
      when is_boolean(approved) do
    url = "/health-safety-reports/#{d4h_safety_report_id}/approval"
    write(context, :post, url, %{approved: approved}, &D4H.SafetyReport.build/1)
  end

  @doc """
  Attaches a photo or PDF to a report (#841 live test 4): `file` is `%{title:, bytes:,
  filename:, content_type:}`. Only the team's admins see it in D4H. `{:ok,
  %D4H.Document{}}`.
  """
  def upload_safety_report_document(context, d4h_safety_report_id, file) do
    form = [
      title: file.title,
      targetResourceType: "HealthSafetyReport",
      targetResourceId: to_string(d4h_safety_report_id),
      restricted: "RESTRICTED",
      file: {file.bytes, filename: file.filename, content_type: file.content_type}
    ]

    write(context, :post, "/documents", {:form, form}, &D4H.Document.build/1)
  end

  @safety_report_fields %{
    "d4h_category_id" => :categoryId,
    "d4h_severity_id" => :severityId,
    "starts_at" => :startsAt,
    "description" => :description,
    "cause" => :cause,
    "measures" => :measures
  }

  # D4H takes the activity's type and id together, and refuses null for both (live test 9).
  defp safety_report_json(attrs) do
    json = rename(attrs, @safety_report_fields)

    json =
      if Map.has_key?(attrs, "place"),
        do:
          Map.put(json, :address, %{
            street: attrs["place"] || "",
            town: "",
            region: "",
            postcode: "",
            country: ""
          }),
        else: json

    json =
      case Coordinate.build(attrs["location"]) do
        {lat, lng} -> Map.put(json, :location, %{lat: lat, lng: lng})
        nil -> json
      end

    json = put_custom_values(json, attrs)

    case attrs do
      %{"target_kind" => kind, "d4h_activity_id" => id} when is_integer(id) ->
        Map.merge(json, %{targetResourceType: String.capitalize(kind), targetResourceId: id})

      _none ->
        json
    end
  end

  defp whiteboard_json(attrs) do
    attrs
    |> rename(%{
      "text" => :text,
      "url" => :url,
      "important" => :important,
      "archived_at" => :archivedAt
    })
    |> Map.update(:archivedAt, nil, &whiteboard_time/1)
    |> Map.reject(fn {key, value} -> key == :archivedAt and is_nil(value) end)
  end

  # D4H takes a time with Z and no offset.
  defp whiteboard_time(%DateTime{} = at), do: at |> DateTime.shift_zone!("Etc/UTC") |> iso()
  defp whiteboard_time(at), do: at

  # A team's own custom fields, their choices, and bundles (#1056 step 4). D4H and SAR
  # Duty Records take the same bodies. Each write answers with what it wrote, so the
  # caller updates the copy without waiting for the sync.

  @custom_field_keys %{
    "target" => :targetResourceType,
    "title" => :title,
    "field_type" => :type,
    "options" => :options,
    "hint" => :hint,
    "required" => :mandatory,
    "restricted" => :restricted,
    "member_privacy" => :memberPrivacy,
    "value_units" => :valueUnits,
    "ordering" => :ordering,
    "d4h_bundle_id" => :resourceBundleId,
    "archived" => :archived
  }

  @doc """
  Adds a custom field. `attrs` has string keys in SAR Duty's words: `target`
  ("incident", "member", …), `title`, `field_type` ("single_choice", …), `options` (a
  list of labels, in order), `hint`, `required`, `restricted` (a boolean), and
  `member_privacy` ("hidden", "viewable", "editable"), with `value_units`, `ordering`,
  `d4h_bundle_id`, and `archived` when given. `{:ok, %D4H.CustomField{}}`.
  """
  def create_custom_field(context, attrs),
    do:
      write(context, :post, "/custom-fields", custom_field_json(attrs), &D4H.CustomField.build/1)

  @doc """
  Changes the keys `attrs` names, as create_custom_field/2 takes them. A field's
  `target`, `field_type`, and `options` never change: D4H's PATCH takes none of them.
  """
  def update_custom_field(context, d4h_custom_field_id, attrs) do
    json = attrs |> Map.drop(~w(target field_type options)) |> custom_field_json()
    url = "/custom-fields/#{d4h_custom_field_id}"
    write(context, :patch, url, json, &D4H.CustomField.build/1)
  end

  @doc "Deletes a custom field. One already gone counts as deleted."
  def delete_custom_field(context, d4h_custom_field_id) do
    request = [method: :delete, url: "/custom-fields/#{d4h_custom_field_id}", retry: false]

    case Req.request(context, request) do
      {:ok, %{status: status}} when status in 200..299 or status == 404 ->
        {:ok, d4h_custom_field_id}

      result ->
        {:error, write_error(result)}
    end
  end

  @doc """
  Adds a choice to a field: `attrs` has `label` and `ordering`. `{:ok, option}` as
  `D4H.CustomField.option/1` builds it. D4H has no DELETE: a choice is archived.
  """
  def create_custom_field_option(context, d4h_custom_field_id, attrs) do
    json = attrs |> custom_field_option_json() |> Map.put(:customFieldId, d4h_custom_field_id)
    write(context, :post, "/custom-field-options", json, &D4H.CustomField.option/1)
  end

  @doc "Changes a choice's `label`, `ordering`, or `archived`, whichever `attrs` names."
  def update_custom_field_option(context, d4h_option_id, attrs) do
    url = "/custom-field-options/#{d4h_option_id}"
    write(context, :patch, url, custom_field_option_json(attrs), &D4H.CustomField.option/1)
  end

  @doc """
  Adds a bundle for one kind's custom fields, such as "incident". `{:ok,
  %D4H.ResourceBundle{}}`. D4H's API cannot rename or delete one.
  """
  def create_resource_bundle(context, target, title, ordering) do
    json = %{
      title: title,
      targetResourceType: "CustomField",
      targetSubResourceType: D4H.CustomField.d4h_target(target),
      ordering: ordering
    }

    write(context, :post, "/resource-bundles", json, &D4H.ResourceBundle.build/1)
  end

  defp custom_field_json(attrs) do
    for {key, value} <- attrs, d4h_key = @custom_field_keys[key], into: %{} do
      {d4h_key, custom_field_value(key, value)}
    end
  end

  defp custom_field_value("target", target), do: D4H.CustomField.d4h_target(target)
  defp custom_field_value("field_type", type), do: String.upcase(type)
  defp custom_field_value("member_privacy", privacy), do: String.upcase(privacy)
  defp custom_field_value("restricted", true), do: "RESTRICTED"
  defp custom_field_value("restricted", false), do: "UNRESTRICTED"

  defp custom_field_value("options", labels),
    do: labels |> Enum.with_index() |> Enum.map(fn {label, i} -> %{label: label, ordering: i} end)

  defp custom_field_value(_key, value), do: value

  defp custom_field_option_json(attrs),
    do: rename(attrs, %{"label" => :label, "ordering" => :ordering, "archived" => :archived})

  @equipment_fields %{
    "title" => "ref",
    # Only Records takes this. D4H's item takes its type from its kind.
    "item_type" => "type",
    "status" => "status",
    "barcode" => "barcode",
    "serial" => "serial",
    "expires_at" => "dateExpires",
    "notes" => "notes",
    # D4H's add needs the kind and the category it's filed under (#1149).
    "d4h_kind_id" => "kindId",
    "d4h_category_id" => "categoryId"
  }

  @doc """
  Adds an equipment item (#271). `item_type` and `status` are SAR Duty's lowercase
  words. `place` is `%{"type" => "EquipmentLocation" | "Equipment" | "Member" | "Team",
  "id" => id}`, or `%{"title" => title}` for a location found or added by its title.
  D4H's add needs `d4h_kind_id` and `d4h_category_id` (#1149), and takes no null, so its
  caller leaves a blank field out of `attrs`, `model` included.
  """
  def create_equipment_item(context, attrs) do
    with {:ok, json} <- equipment_json(context, attrs),
         do: write(context, :post, "/equipment", json, &D4H.EquipmentItem.build/1)
  end

  @doc """
  Changes an item. Only Records takes every field: D4H's PATCH changes the status,
  barcode, and notes, and moves items in its web app. Cleared notes go as null.
  """
  def update_equipment_item(context, d4h_equipment_id, attrs) do
    url = "/equipment/#{d4h_equipment_id}"

    with {:ok, json} <- equipment_json(context, attrs),
         do: write(context, :patch, url, json, &D4H.EquipmentItem.build/1)
  end

  @doc "Deletes an item and its usages. Records refuses one with items inside it."
  def delete_equipment_item(context, d4h_equipment_id),
    do:
      write(context, :delete, "/equipment/#{d4h_equipment_id}", nil, fn _body ->
        d4h_equipment_id
      end)

  @doc """
  One item as the service has it now, for a save that must not set a retired item's
  status (#1149). `{:ok, item}` or `{:error, error}`.
  """
  def fetch_equipment_item(context, d4h_equipment_id) do
    case Req.request(context, url: "/equipment/#{d4h_equipment_id}") do
      {:ok, %{status: 200, body: %{} = body}} -> {:ok, D4H.EquipmentItem.build(body)}
      {:ok, response} -> {:error, D4H.Error.exception(response)}
      {:error, error} -> {:error, error |> Exception.message() |> D4H.Error.exception()}
    end
  end

  @doc """
  Retires an item on the day `retired_at` starts, with an optional reason and note
  (#1149). D4H moves it and every item inside it to the team, and deletes its open
  repairs. The note goes to the item's status history, never its notes.
  """
  def retire_equipment_item(context, d4h_equipment_id, attrs) do
    json =
      %{
        "direction" => "RETIRE",
        "date" => attrs["retired_at"],
        "reasonId" => attrs["d4h_retired_reason_id"],
        "statusChangeNote" => attrs["note"]
      }
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    url = "/equipment/#{d4h_equipment_id}/retire"
    write(context, :post, url, json, &D4H.EquipmentItem.build/1)
  end

  @doc "Returns a retired item to service, with the team, its date and reason cleared."
  def return_equipment_item(context, d4h_equipment_id) do
    url = "/equipment/#{d4h_equipment_id}/retire"
    write(context, :post, url, %{"direction" => "UNRETIRE"}, &D4H.EquipmentItem.build/1)
  end

  @equipment_lists %{
    brand: "/equipment-brands",
    model: "/equipment-models",
    place: "/equipment-locations",
    kind: "/equipment-kinds"
  }

  @doc """
  Renames one of the team's brands, models, places, or kinds (#1149), `list` `:brand`,
  `:model`, `:place`, or `:kind`. D4H renames it on every item that has it.
  """
  def rename_equipment_record(context, list, d4h_id, title) do
    url = "#{Map.fetch!(@equipment_lists, list)}/#{d4h_id}"
    write(context, :patch, url, %{"title" => title}, fn _body -> d4h_id end)
  end

  def delete_equipment_record(context, list, d4h_id) do
    url = "#{Map.fetch!(@equipment_lists, list)}/#{d4h_id}"
    write(context, :delete, url, nil, fn _body -> d4h_id end)
  end

  @doc """
  Merges a brand or model into another (#1149), `list` `:brand` or `:model`. The
  destination gets the origin's items, and a brand's models, and the origin goes. D4H
  moves models of a shared name over as they are; Records merges them.
  """
  def merge_equipment_records(context, list, origin_id, destination_id)
      when list in [:brand, :model] do
    url = "#{Map.fetch!(@equipment_lists, list)}/merge"
    json = %{"originId" => origin_id, "destinationId" => destination_id}
    write(context, :post, url, json, fn _body -> destination_id end)
  end

  @doc """
  Adds a kind, the app's category, to a team on SAR Duty Records (#1149), with
  `item_type` equipment, vehicle, or supply. D4H's add needs a category of its own, so
  a D4H team adds kinds in D4H.
  """
  def create_equipment_kind(context, title, item_type) do
    json = %{"title" => title, "type" => String.upcase(item_type)}
    write(context, :post, "/equipment-kinds", json, &D4H.EquipmentKind.build/1)
  end

  defp equipment_json(context, attrs) do
    json =
      attrs
      |> rename(@equipment_fields)
      |> Map.new(fn
        {key, value} when key in ["type", "status"] and is_binary(value) ->
          {key, String.upcase(value)}

        pair ->
          pair
      end)
      |> put_custom_values(attrs)

    with {:ok, json} <- put_brand_and_model(json, context, attrs) do
      case place_json(context, attrs["place"]) do
        {:ok, nil} -> {:ok, json}
        {:ok, location} -> {:ok, Map.put(json, "location", location)}
        error -> error
      end
    end
  end

  # D4H's item change takes no brand or model, but its add does (#1142, #1149).
  defp put_brand_and_model(json, context, attrs) do
    if Map.has_key?(attrs, "brand") or Map.has_key?(attrs, "model") do
      put_brand_and_model_ids(json, context, attrs)
    else
      {:ok, json}
    end
  end

  defp brand_and_model_ids(_context, brand, _model) when brand in [nil, ""],
    do: {:ok, %{"brandId" => nil, "modelId" => nil}}

  defp brand_and_model_ids(context, brand, model) do
    with {:ok, brand_id} <- find_titled(context, "/equipment-brands", brand, %{}, title: brand),
         {:ok, model_id} <- model_id(context, brand_id, model),
         do: {:ok, %{"brandId" => brand_id, "modelId" => model_id}}
  end

  # A D4H add names no model when it has none, since D4H's add takes no null (#1149).
  defp put_brand_and_model_ids(json, context, %{"brand" => brand} = attrs)
       when not is_map_key(attrs, "model") do
    with {:ok, ids} <- brand_and_model_ids(context, brand, nil),
         do: {:ok, Map.merge(json, Map.delete(ids, "modelId"))}
  end

  defp put_brand_and_model_ids(json, context, attrs) do
    with {:ok, ids} <- brand_and_model_ids(context, attrs["brand"], attrs["model"]),
         do: {:ok, Map.merge(json, ids)}
  end

  defp model_id(_context, _brand_id, model) when model in [nil, ""], do: {:ok, nil}

  defp model_id(context, brand_id, model),
    do:
      find_titled(context, "/equipment-models", model, %{brandId: brand_id},
        title: model,
        brand_id: brand_id
      )

  defp place_json(_context, nil), do: {:ok, nil}

  defp place_json(context, %{"title" => title}) do
    with {:ok, id} <- find_titled(context, "/equipment-locations", title, %{}, []),
         do: {:ok, %{resourceType: "EquipmentLocation", id: id}}
  end

  defp place_json(context, %{"type" => "Team"}),
    do: {:ok, %{resourceType: "Team", id: Req.Request.get_private(context, :d4h_team_id)}}

  defp place_json(_context, %{"type" => type, "id" => id}),
    do: {:ok, %{resourceType: type, id: id}}

  # Found ignoring case, or added with `extra`, so a retry after a failed item write finds
  # what the first try added. `params` narrows Records' list: its `title` matches part of
  # a title in any case (#1142), so a save fetches its few matches, not every brand.
  defp find_titled(context, url, title, extra, params) do
    found =
      context
      |> fetch_all(url, &{&1["id"], &1["title"]}, params)
      |> Enum.find(fn {_id, t} -> String.downcase(t || "") == String.downcase(title) end)

    case found do
      {id, _title} -> {:ok, id}
      nil -> write(context, :post, url, Map.put(extra, :title, title), & &1["id"])
    end
  rescue
    error in D4H.Error -> {:error, error}
    error in Req.TransportError -> {:error, write_error({:error, error})}
  end

  defp activity_json(attrs) do
    json = rename(attrs, @activity_fields)

    json
    |> put_tracking_number()
    |> put_activity_address(attrs)
    |> put_activity_location(attrs)
    |> put_custom_values(attrs)
  end

  # D4H won't publish an activity whose tracking number is null: it answers 409 "cannot
  # be marked ready for approval or published" (South Fraser, 2026-10-28). So none is "".
  defp put_tracking_number(%{"trackingNumber" => nil} = json),
    do: Map.put(json, "trackingNumber", "")

  defp put_tracking_number(json), do: json

  # Custom field values (#681) of an activity, member, or item, a map of D4H field id to
  # a string, a list of option ids, or nil to clear it. D4H keeps the fields a write leaves out, and takes nil, not [],
  # to clear a choice (tested 2026-10-28).
  defp put_custom_values(json, %{"custom_values" => values}) when map_size(values) > 0 do
    list =
      values
      |> Enum.sort()
      |> Enum.map(fn {id, value} -> %{id: String.to_integer(id), value: value} end)

    Map.put(json, "customFieldValues", list)
  end

  defp put_custom_values(json, _attrs), do: json

  # The place is the whole address, so the other parts are emptied. D4H refuses null in
  # them (400 "malformed"), so empty is "".
  defp put_activity_address(json, %{"place" => place}),
    do:
      Map.put(json, "address", %{
        street: place || "",
        town: "",
        region: "",
        postcode: "",
        country: ""
      })

  defp put_activity_address(json, _attrs), do: json

  # The pin, "lat,lng" (#610). D4H takes no null location, so no pin is 0,0, which the
  # sync reads as none (Activity.pin/1).
  defp put_activity_location(json, %{"location" => location}) do
    {lat, lng} = Coordinate.build(location) || {0, 0}
    Map.put(json, "location", %{latitude: lat, longitude: lng})
  end

  defp put_activity_location(json, _attrs), do: json

  @doc """
  Sets a member's photo to `bytes`, a JPEG (#1028).

  Records takes a PUT on the image, its own, and answers with the member. D4H takes a
  document on the member with `profile` set, which its spec (7.6.1) calls "Whether this
  document is the profile image", and answers with the document. Tried live on a real
  member on 2026-11-12: the member's image is the new photo at once.

  D4H keeps the photo it replaces as a plain attachment on the member, so each change
  would leave one behind. The old profile documents are listed first, because once
  replaced they look like any other file on the member, and deleted after the new one
  is in. A failed list or delete only leaves the old photo attached.
  """
  def set_member_photo(context, d4h_member_id, bytes) when is_binary(bytes) do
    case Req.Request.get_private(context, :write_service) do
      :records ->
        url = "/members/#{d4h_member_id}/image"
        write(context, :put, url, {:body, bytes}, &D4H.Member.build/1)

      :d4h ->
        file = {bytes, filename: "photo.jpg", content_type: "image/jpeg"}
        set_profile_document(context, {"Member", d4h_member_id}, "Photo", file)
    end
  end

  @doc """
  Sets the team's logo to `bytes`, a PNG (#1075), the way member photos go: Records
  takes a PUT on the team's image and answers with the document; D4H takes a document on
  the team with `profile` set (tried live on DMS Testing, 2026-11-13) and keeps the old
  one as a plain attachment, so the old profile documents go once the new one is in.
  """
  def set_team_logo(context, bytes) when is_binary(bytes) do
    d4h_team_id = Req.Request.get_private(context, :d4h_team_id)

    case Req.Request.get_private(context, :write_service) do
      :records ->
        write(context, :put, "/teams/#{d4h_team_id}/image", {:body, bytes}, &D4H.Document.build/1)

      :d4h ->
        file = {bytes, filename: "logo.png", content_type: "image/png"}
        set_profile_document(context, {"Team", d4h_team_id}, "Logo", file)
    end
  end

  @doc """
  Removes the team's logo (#1075). Records takes a DELETE on the image; on D4H, deleting
  the team's profile documents leaves no logo, not an older one. `{:ok, _}` or
  `{:error, %D4H.Error{}}`.
  """
  def remove_team_logo(context) do
    d4h_team_id = Req.Request.get_private(context, :d4h_team_id)

    case Req.Request.get_private(context, :write_service) do
      :records ->
        write(context, :delete, "/teams/#{d4h_team_id}/image", nil, & &1)

      :d4h ->
        with {:ok, ids} <- profile_document_ids(context, {"Team", d4h_team_id}),
             :ok <- delete_documents(context, ids),
             do: {:ok, d4h_team_id}
    end
  end

  defp set_profile_document(context, {type, id} = target, title, file) do
    old_ids =
      case profile_document_ids(context, target) do
        {:ok, ids} -> ids
        {:error, _error} -> []
      end

    form = [
      title: title,
      targetResourceType: type,
      targetResourceId: to_string(id),
      profile: "true",
      file: file
    ]

    with {:ok, document} <-
           write(context, :post, "/documents", {:form, form}, &D4H.Document.build/1) do
      Enum.each(old_ids, &Req.delete(context, url: "/documents/#{&1}", retry: false))
      {:ok, document}
    end
  end

  @doc """
  Removes a member's photo (#1028). Records takes a DELETE on the image, its own. On
  D4H, deleting the member's profile document leaves no photo; D4H doesn't go back to an
  older one (tried live, 2026-11-12). A list that fails is a failed remove, so the page
  never says a photo went when it didn't. `{:ok, _}` or `{:error, %D4H.Error{}}`.
  """
  def remove_member_photo(context, d4h_member_id) do
    case Req.Request.get_private(context, :write_service) do
      :records ->
        write(context, :delete, "/members/#{d4h_member_id}/image", nil, &D4H.Member.build/1)

      :d4h ->
        with {:ok, ids} <- profile_document_ids(context, {"Member", d4h_member_id}),
             :ok <- delete_documents(context, ids),
             do: {:ok, d4h_member_id}
    end
  end

  # Stops at the first refusal, which is the answer.
  defp delete_documents(_context, []), do: :ok

  defp delete_documents(context, [id | ids]) do
    with {:ok, _body} <- write(context, :delete, "/documents/#{id}", nil, & &1),
         do: delete_documents(context, ids)
  end

  defp profile_document_ids(context, {type, id}) do
    params = [target_resource_type: type, target_resource_id: id, profile: true]

    case Req.get(context, url: "/documents", params: params, retry: false) do
      {:ok, %{status: 200, body: %{"results" => results}}} ->
        {:ok, Enum.map(results, & &1["id"])}

      result ->
        {:error, write_error(result)}
    end
  end

  defp member_json(attrs) do
    attrs
    |> rename(@member_fields)
    |> put_day("startsAt")
    |> then(fn json ->
      if Map.has_key?(attrs, "phone"),
        do: Map.put(json, "phone", %{mobile: attrs["phone"]}),
        else: json
    end)
    |> put_contact(attrs, "primary_emergency_contact", "primaryEmergencyContact")
    |> put_contact(attrs, "secondary_emergency_contact", "secondaryEmergencyContact")
    |> put_custom_values(attrs)
  end

  defp put_day(json, key) do
    if Map.has_key?(json, key), do: Map.update!(json, key, &D4H.Parse.day_text/1), else: json
  end

  # D4H merges the contact it gets with the one it has, so a cleared field goes as "".
  defp put_contact(json, attrs, name, d4h_name) do
    case attrs[name] do
      %{} = contact ->
        fields = D4H.Member.contact_fields()
        Map.put(json, d4h_name, Map.new(fields, fn {k, d4h_k} -> {d4h_k, contact[k] || ""} end))

      nil ->
        json
    end
  end

  defp rename(attrs, fields) do
    for {name, d4h_name} <- fields, Map.has_key?(attrs, name), into: %{} do
      {d4h_name, attrs[name]}
    end
  end

  # `payload` is a JSON map, `{:body, bytes}` for a file, `{:form, fields}` for a
  # multipart form, or nil for none.
  defp write(context, method, url, payload, build) do
    options = [method: method, url: url, retry: false] ++ payload_options(payload)

    case Req.request(context, options) do
      {:ok, %{status: status} = response} when status in 200..299 -> {:ok, build.(response.body)}
      result -> {:error, write_error(result)}
    end
  end

  defp payload_options(nil), do: []

  defp payload_options({:body, bytes}),
    do: [body: bytes, headers: %{"content-type" => "application/octet-stream"}]

  defp payload_options({:form, fields}), do: [form_multipart: fields]
  defp payload_options(json), do: [json: json]

  defp iso(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
end
