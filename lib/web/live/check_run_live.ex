defmodule Web.CheckRunLive do
  use Web,
      {:live_view_narrow_layout,
       access: :team,
       view_events:
         ~w(pick answer all-ok validate scanned scan_failed remove toggle label undo-label
            inside-next remove-extra something change-extra something-add something-cancel
            cancel-upload remove-photo),
       member_events: ["save"]}

  import Web.Components.FileDrop
  import Web.Components.Scanner

  alias App.Adapter.D4H
  alias App.Model.Check
  alias App.Model.Checklist
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.Team
  alias App.Operation.SaveCheck
  alias App.Repo
  alias App.ViewData.CheckDue
  alias App.ViewData.EquipmentList
  alias Service.Format
  alias Web.CheckSticker
  alias Web.CheckText
  alias Web.Components.Reply

  # Running a check (#407), /teams/:subdomain/equipment/:id/checks/new: the page an item's
  # sticker opens, on a phone, for anyone logged in to the team. Each line gets OK,
  # Problem, or Skip; a Problem on a line with no open problem says what's wrong, and its
  # box asks to take the item out of service. All OK answers every line not answered yet.
  # A check is a member's (Reply.replier/2), so someone with none sees no Save check.
  # Saving checks again under the item's lock (App.Operation.SaveCheck). See
  # docs/checklists.md.
  #
  # Check several scans more stickers onto the page, each item an entry with its own
  # answers, and Save checks saves one check per item, one at a time (R48–R54).
  #
  # A contents checklist lists what the copy says is directly inside the item first, each
  # answered Here or Missing, keyed `{:item, id}`. Its scanner reads item barcodes and
  # marks a listed item Here; it has no Check several.
  #
  # The sticker's link is this page's address: once printed it never moves.
  def mount(%{"id" => id} = params, _session, socket) do
    team = socket.assigns.current_team
    if !Team.checklists?(team), do: raise(Web.Status.NotFound)
    item = EquipmentItem.find!(team, id)
    now = DateTime.utc_now()

    socket
    |> assign(
      page_title: "Check #{item.title}",
      item: item,
      place: place(item),
      member: Reply.replier(socket.assigns, now),
      today: Service.Period.today(now, team.timezone),
      scan_failed: false
    )
    |> allow_upload(:photo,
      accept: ~w(image/*),
      max_entries: 1,
      max_file_size: Service.MemberFile.max_bytes(),
      auto_upload: true
    )
    |> load_checklists(params["checklist"])
    |> then(&{:ok, &1})
  end

  defp place(item) do
    [EquipmentItem.model_label(item), EquipmentList.where_of(item)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp load_checklists(socket, wanted) do
    %{current_team: team, item: item} = socket.assigns
    checklists = Checklist.covering(item)

    due =
      team
      |> CheckDue.load(checklists, DateTime.utc_now())
      |> Map.new(fn {id, entry} -> {id, CheckDue.due_for(entry, item)} end)

    picked =
      Enum.find(checklists, &("#{&1.id}" == "#{wanted}")) ||
        checklists
        |> Enum.with_index()
        |> Enum.min_by(fn {c, i} -> {due_order(due[c.id]), i} end, fn -> {nil, nil} end)
        |> elem(0)

    socket
    |> assign(checklists: checklists, due: due)
    |> pick(picked)
  end

  defp due_order(nil), do: :infinity
  defp due_order(date), do: Date.to_gregorian_days(date)

  defp pick(socket, checklist) do
    socket
    |> assign(
      checklist: checklist,
      entries: [entry(socket.assigns.item)],
      several?: false,
      opened: MapSet.new(),
      picture: nil,
      labels: %{},
      labeling: nil,
      extras: [],
      something: nil,
      inside_next: nil
    )
    |> load_contents()
  end

  defp load_contents(%{assigns: %{checklist: nil}} = socket),
    do: assign(socket, contents: [], inside: %{}, own_check: %{}, scanned: MapSet.new())

  defp load_contents(socket) do
    %{checklist: checklist, item: item} = socket.assigns
    contents = Checklist.contents(checklist, item)
    inside = EquipmentItem.inside_counts(contents)

    own_check = own_checks(contents, inside)

    socket
    |> assign(contents: contents, inside: inside, own_check: own_check, scanned: MapSet.new())
    |> keep_fixes(Enum.map(contents, & &1.id), own_check)
  end

  defp own_checks(contents, inside) do
    for item <- contents,
        is_map_key(inside, item.id),
        checklist = item |> Checklist.covering() |> Enum.find(& &1.contents),
        into: %{},
        do: {item.id, checklist.id}
  end

  defp keep_fixes(socket, listed, own_check) do
    socket
    |> update(:labels, &Map.take(&1, listed))
    |> update(:inside_next, &if(is_map_key(own_check, &1), do: &1))
    |> update(:labeling, &if(&1 in listed, do: &1))
  end

  # Notes, boxes, and readings are by position, as the form sends them.
  defp entry(item, answers \\ %{}) do
    problems = EquipmentProblem.open_for_item(item)

    %{
      item: item,
      answers: answers,
      notes: %{},
      outs: %{},
      contents_notes: %{},
      contents_outs: %{},
      readings: %{},
      errors: %{},
      message: nil,
      problems: problems,
      shown: Map.new(problems, &{EquipmentProblem.key(&1), &1}),
      closed_keys: MapSet.new(),
      last_readings: Check.last_readings(item)
    }
  end

  defp all_ok(answers, checklist, contents \\ []) do
    checklist
    |> Checklist.check_lines()
    |> Enum.map(&Checklist.line_key/1)
    |> Map.from_keys("ok")
    |> Map.merge(Map.new(contents, &{{:item, &1.id}, "here"}))
    |> Map.merge(answers)
  end

  defp update_entry(socket, id, fun) do
    update(socket, :entries, fn entries ->
      Enum.map(entries, &if("#{&1.item.id}" == "#{id}", do: fun.(&1), else: &1))
    end)
  end

  def handle_event("pick", %{"checklist_id" => id}, socket) do
    checklist = Enum.find(socket.assigns.checklists, &("#{&1.id}" == id))
    {:noreply, pick(socket, checklist)}
  end

  def handle_event("answer", %{"contents" => id, "answer" => answer}, socket)
      when answer in ["here", "missing"] do
    key = {:item, String.to_integer(id)}

    {:noreply,
     update_entry(
       socket,
       socket.assigns.item.id,
       &%{&1 | answers: Map.put(&1.answers, key, answer)}
     )}
  end

  def handle_event("answer", %{"key" => key, "answer" => answer} = params, socket) do
    id = params["item"] || socket.assigns.item.id
    {:noreply, update_entry(socket, id, &%{&1 | answers: Map.put(&1.answers, key, answer)})}
  end

  # A line answered Problem, Skip, or Missing keeps its answer, note, and box.
  def handle_event("all-ok", _params, socket) do
    %{checklist: checklist, contents: contents} = socket.assigns

    {:noreply,
     update_entry(
       socket,
       socket.assigns.item.id,
       &%{&1 | answers: all_ok(&1.answers, checklist, contents)}
     )}
  end

  def handle_event("validate", params, socket),
    do: {:noreply, socket |> take_fields(params) |> take_something(params)}

  def handle_event(
        "scanned",
        %{"code" => code},
        %{assigns: %{checklist: %{contents: true}}} = socket
      ),
      do: {:noreply, contents_scan(socket, String.trim(code))}

  def handle_event("scanned", %{"code" => code}, socket) do
    case scan(socket.assigns, code) do
      {:nothing, _item} -> {:noreply, socket}
      {{:add, text}, item} -> {:noreply, socket |> add(item) |> scanned(:success, text)}
      {{:error, text}, _item} -> {:noreply, scanned(socket, :danger, text)}
    end
  end

  def handle_event("scan_failed", _params, socket),
    do: {:noreply, assign(socket, scan_failed: true)}

  def handle_event("remove", %{"id" => id}, socket) do
    own = "#{socket.assigns.item.id}"

    {:noreply,
     update(socket, :entries, fn entries ->
       Enum.reject(entries, &("#{&1.item.id}" == id and id != own))
     end)}
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    id = String.to_integer(id)

    {:noreply,
     update(socket, :opened, fn opened ->
       if MapSet.member?(opened, id), do: MapSet.delete(opened, id), else: MapSet.put(opened, id)
     end)}
  end

  def handle_event("label", %{"id" => id}, socket) do
    id = String.to_integer(id)
    {:noreply, update(socket, :labeling, &if(&1 == id, do: nil, else: id))}
  end

  def handle_event("undo-label", %{"id" => id}, socket),
    do: {:noreply, update(socket, :labels, &Map.delete(&1, String.to_integer(id)))}

  def handle_event("inside-next", %{"id" => id}, socket) do
    id = String.to_integer(id)
    {:noreply, update(socket, :inside_next, &if(&1 == id, do: nil, else: id))}
  end

  def handle_event("remove-extra", %{"key" => key}, socket) do
    key = String.to_integer(key)
    {:noreply, update(socket, :extras, &Enum.reject(&1, fn extra -> extra.key == key end))}
  end

  def handle_event("something", _params, socket) do
    something = %{key: nil, title: "", barcode: "", note: "", photo: nil, errors: %{}}
    {:noreply, assign(socket, something: something, labeling: nil)}
  end

  def handle_event("change-extra", %{"key" => key}, socket) do
    extra = Enum.find(socket.assigns.extras, &("#{&1.key}" == key))

    something =
      extra && extra |> Map.take([:key, :title, :photo]) |> Map.merge(form_values(extra))

    {:noreply, assign(socket, something: something, labeling: nil)}
  end

  def handle_event("something-cancel", _params, socket),
    do: {:noreply, socket |> cancel_photos() |> assign(something: nil)}

  def handle_event("cancel-upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :photo, ref)}

  def handle_event("remove-photo", _params, socket),
    do: {:noreply, update(socket, :something, &(&1 && %{&1 | photo: nil}))}

  def handle_event("something-add", _params, socket) do
    socket = update(socket, :something, &(&1 && %{&1 | errors: %{}}))
    {:noreply, socket |> take_photo() |> add_something()}
  end

  def handle_event("save", params, socket) do
    socket = socket |> take_fields(params) |> take_something(params)

    cond do
      socket.assigns.something ->
        {:noreply, something_error(socket, :open, "Select Add or Cancel first.")}

      socket.assigns.several? ->
        save_several(socket)

      true ->
        save_one(socket, hd(socket.assigns.entries))
    end
  end

  defp contents_scan(socket, ""), do: socket

  defp contents_scan(%{assigns: %{labeling: id}} = socket, code) when is_integer(id) do
    item = Enum.find(socket.assigns.contents, &(&1.id == id))

    case claim(socket.assigns, code, {:item, id}) do
      :ok ->
        socket
        |> update(:labels, &Map.put(&1, id, code))
        |> assign(labeling: nil)
        |> answer_here(id)
        |> scanned(:success, "#{code} is #{item.title}’s label.")

      {:error, text} ->
        scanned(socket, :danger, text)
    end
  end

  defp contents_scan(%{assigns: %{something: %{} = something}} = socket, code) do
    case claim(socket.assigns, code, {:extra, something.key}) do
      :ok ->
        name = if something.title == "", do: "the new item", else: something.title

        socket
        |> assign(something: %{something | barcode: code, errors: %{}})
        |> scanned(:success, "#{code} is #{name}’s label.")

      {:error, text} ->
        scanned(socket, :danger, text)
    end
  end

  defp contents_scan(socket, code) do
    case scan_barcode(socket.assigns, code) do
      {:here, item} -> scanned_here(socket, item)
      {:also_here, found} -> add_also_here(socket, found)
      {:inside, text} -> scanned(socket, :success, text)
      {:error, text} -> scanned(socket, :danger, text)
    end
  end

  defp scanned_here(socket, item) do
    socket
    |> answer_here(item.id)
    |> update(:scanned, &MapSet.put(&1, item.id))
    |> scanned(:success, "#{item.title} is here.")
  end

  defp add_also_here(socket, found) do
    socket
    |> update(:extras, &put_extra(&1, %{key: next_key(), kind: :also_here, item: found}))
    |> scanned(:danger, also_here_text(socket.assigns.current_team, found))
  end

  defp answer_here(socket, id) do
    update_entry(socket, socket.assigns.item.id, fn entry ->
      %{entry | answers: Map.put(entry.answers, {:item, id}, "here")}
    end)
  end

  defp also_here_text(team, found),
    do:
      "#{D4H.service_name(team)} has #{found.title} #{CheckText.where_it_is(found)}. It’s on the list as also here."

  defp next_key, do: System.unique_integer([:positive])

  defp claim(assigns, code, self) do
    key = EquipmentItem.code_key(code)

    item =
      case self do
        {:item, id} -> Enum.find(assigns.contents, &(&1.id == id))
        _extra -> nil
      end

    case pending_holder(assigns, key, self) do
      nil ->
        case EquipmentItem.claim_code(assigns.current_team.id, code, item) do
          :ok -> :ok
          {:taken, holder} -> {:error, EquipmentItem.code_taken_text(holder)}
        end

      title ->
        {:error, "#{title} has this label."}
    end
  end

  defp pending_holder(%{labels: labels, contents: contents, extras: extras}, key, self) do
    Enum.find_value(labels, fn {id, label} ->
      {:item, id} != self and EquipmentItem.code_key(label) == key and
        Enum.find_value(contents, &(&1.id == id && &1.title))
    end) ||
      Enum.find_value(extras, fn extra ->
        extra.kind == :not_in_d4h and {:extra, extra.key} != self and
          EquipmentItem.code_key(extra.barcode) == key and extra.title
      end)
  end

  defp scan_barcode(%{current_team: team, contents: contents, labels: labels} = assigns, code) do
    key = EquipmentItem.code_key(code)
    labelled = Enum.find(contents, &(EquipmentItem.code_key(labels[&1.id]) == key))
    found = EquipmentItem.find_by_code(team.id, code)

    cond do
      labelled -> {:here, labelled}
      found == nil -> {:error, "No item has the barcode #{code}."}
      listed = Enum.find(contents, &(&1.id == found.id)) -> {:here, listed}
      true -> elsewhere(assigns, found)
    end
  end

  defp elsewhere(%{item: own, extras: extras}, found) do
    cond do
      found.id == own.id ->
        {:error, "That’s #{own.title} itself."}

      found.status not in Checklist.covered_statuses() ->
        {:error,
         "#{found.title} is #{String.downcase(EquipmentItem.status_label(found.status))}, so this check doesn't list it."}

      Enum.any?(extras, &(&1.kind == :also_here and &1.item.id == found.id)) ->
        {:error, "#{found.title} is on the list as also here."}

      EquipmentItem.within?(found, own) ->
        {:inside, "#{found.title} is #{CheckText.where_it_is(found)}."}

      true ->
        {:also_here, found}
    end
  end

  defp take_something(%{assigns: %{something: %{} = something}} = socket, %{"something" => sent}) do
    values = %{
      title: sent["title"] || "",
      barcode: sent["barcode"] || "",
      note: sent["note"] || ""
    }

    assign(socket, something: Map.merge(something, values))
  end

  defp take_something(socket, _params), do: socket

  defp form_values(%{kind: :not_in_d4h} = extra),
    do: %{barcode: extra.barcode || "", note: extra.note || "", errors: %{}}

  defp cancel_photos(socket) do
    Enum.reduce(socket.assigns.uploads.photo.entries, socket, &cancel_upload(&2, :photo, &1.ref))
  end

  # The photo is kept, re-encoded with its metadata gone, until the check saves.
  defp take_photo(%{assigns: %{something: nil}} = socket), do: socket

  defp take_photo(socket) do
    if Enum.all?(socket.assigns.uploads.photo.entries, & &1.done?),
      do: consume_photo(socket),
      else: something_error(socket, :photo, "Wait for the photo to upload, or remove it.")
  end

  defp consume_photo(socket) do
    taken =
      consume_uploaded_entries(socket, :photo, fn %{path: path}, entry ->
        {:ok, keep_photo(File.read!(path), entry.client_name)}
      end)

    case taken do
      [] -> socket
      [{:ok, photo}] -> update(socket, :something, &%{&1 | photo: photo})
      [{:error, text}] -> something_error(socket, :photo, text)
    end
  end

  defp keep_photo(bytes, name) do
    with {:ok, %{content_type: "image/jpeg", bytes: jpeg}} <-
           Service.MemberFile.prepare(bytes, name),
         {:ok, thumb} <- Service.Image.jpeg(jpeg, 160) do
      {:ok, %{bytes: jpeg, thumb: Base.encode64(thumb)}}
    else
      {:ok, _pdf} -> {:error, "Select a photo."}
      {:error, text} when is_binary(text) -> {:error, text}
      {:error, _reason} -> {:error, "SAR Duty cannot read this photo. Select another photo."}
    end
  end

  defp something_error(socket, field, text),
    do: update(socket, :something, &%{&1 | errors: Map.put(&1.errors, field, text)})

  defp add_something(%{assigns: %{something: nil}} = socket), do: socket
  defp add_something(%{assigns: %{something: %{errors: %{photo: _}}}} = socket), do: socket

  defp add_something(socket) do
    %{something: something, extras: extras} = socket.assigns
    extra = something_extra(something)

    case something_problem(socket.assigns, extra) do
      nil -> assign(socket, extras: put_extra(extras, extra), something: nil)
      {field, text} -> something_error(socket, field, text)
    end
  end

  defp something_extra(something) do
    %{
      key: something.key || next_key(),
      kind: :not_in_d4h,
      title: String.trim(something.title),
      barcode: blank_nil(something.barcode),
      note: blank_nil(something.note),
      photo: something.photo
    }
  end

  defp blank_nil(text), do: if(String.trim(text) != "", do: String.trim(text))

  defp something_problem(assigns, %{title: title} = extra) do
    same? =
      Enum.any?(assigns.extras, fn other ->
        other.kind == :not_in_d4h and other.key != extra.key and
          Checklist.line_key(other.title) == Checklist.line_key(title)
      end)

    cond do
      title == "" -> {:title, "Enter its name."}
      same? -> {:title, "#{title} is on the list already."}
      extra.barcode -> label_problem(claim(assigns, extra.barcode, {:extra, extra.key}))
      true -> nil
    end
  end

  defp label_problem(:ok), do: nil
  defp label_problem({:error, text}), do: {:barcode, text}

  defp put_extra(extras, extra) do
    if Enum.any?(extras, &(&1.key == extra.key)),
      do: Enum.map(extras, &if(&1.key == extra.key, do: extra, else: &1)),
      else: List.insert_at(extras, -1, extra)
  end

  defp scan(%{current_team: team, checklist: checklist, entries: entries, item: own}, code) do
    item = (id = CheckSticker.item_id(code, team)) && EquipmentItem.get(team, id)
    covered? = item != nil and Checklist.covers?(checklist, item)
    listed = [own.id | Enum.map(entries, & &1.item.id)]
    {CheckSticker.scan(team, checklist, item, covered?, listed), item}
  end

  defp add(socket, item) do
    checklist = socket.assigns.checklist

    entries =
      if socket.assigns.several?,
        do: socket.assigns.entries,
        else: Enum.map(socket.assigns.entries, &%{&1 | answers: all_ok(&1.answers, checklist)})

    assign(socket,
      entries: List.insert_at(entries, -1, entry(item, all_ok(%{}, checklist))),
      several?: true
    )
  end

  defp scanned(socket, kind, text) do
    socket
    |> assign(picture: %{kind: kind, text: text})
    |> push_event("scan-sound", %{sound: if(kind == :success, do: :ok, else: :error)})
  end

  # A closed item sends nothing, so it keeps what it had.
  defp take_fields(socket, params) do
    own = socket.assigns.item.id

    update(socket, :entries, fn entries ->
      Enum.map(entries, &take_entry_fields(&1, params, own))
    end)
  end

  defp take_entry_fields(entry, params, own) do
    sent =
      if entry.item.id == own,
        do: params,
        else: get_in(params, ["several", "#{entry.item.id}"]) || %{}

    %{
      entry
      | notes: Map.merge(entry.notes, Map.get(sent, "notes", %{})),
        outs: Map.merge(entry.outs, Map.get(sent, "out", %{})),
        contents_notes: Map.merge(entry.contents_notes, Map.get(sent, "contents_notes", %{})),
        contents_outs: Map.merge(entry.contents_outs, Map.get(sent, "contents_out", %{})),
        readings: Map.merge(entry.readings, Map.get(sent, "readings", %{}))
    }
  end

  defp read(entry, checklist, contents \\ []) do
    shown_ids = Map.new(entry.shown, fn {key, problem} -> {key, problem.id} end)
    params = form_params(entry, checklist, contents)

    case SaveCheck.read_form(checklist, params, shown_ids, contents) do
      {:ok, read} ->
        {:ok,
         Map.merge(read, %{
           checklist_id: checklist.id,
           opened_at: checklist.updated_at,
           shown: shown_ids,
           contents: Enum.map(contents, & &1.id)
         })}

      {:error, errors} ->
        {:error, errors}
    end
  end

  defp form_params(entry, checklist, contents) do
    lines = Checklist.check_lines(checklist)

    %{
      "contents" =>
        Map.new(contents, fn item ->
          {"#{item.id}",
           %{
             "answer" => entry.answers[{:item, item.id}],
             "note" => entry.contents_notes["#{item.id}"] || "",
             "out_of_service" => entry.contents_outs["#{item.id}"] || "false"
           }}
        end),
      "answers" =>
        lines
        |> Enum.with_index()
        |> Map.new(fn {line, i} ->
          key = Checklist.line_key(line)

          {key,
           %{
             "answer" => entry.answers[key],
             "note" => entry.notes["#{i}"] || "",
             "out_of_service" => entry.outs["#{i}"] || "false"
           }}
        end),
      "readings" =>
        checklist.readings
        |> Enum.with_index()
        |> Map.new(fn {name, i} -> {name, entry.readings["#{i}"] || ""} end)
    }
  end

  defp save_one(socket, entry) do
    case read(entry, socket.assigns.checklist, socket.assigns.contents) do
      {:ok, form} ->
        {:noreply, call_one(socket, entry.item, Map.merge(form, fixes(socket.assigns)))}

      {:error, errors} ->
        {:noreply, update_entry(socket, entry.item.id, &%{&1 | errors: errors})}
    end
  end

  defp fixes(%{labels: labels, extras: extras}) do
    %{
      labels: labels,
      extras:
        Enum.map(extras, fn
          %{kind: :also_here, item: item} ->
            %{kind: :also_here, found_id: item.id}

          other ->
            other
            |> Map.take([:kind, :title, :barcode, :note])
            |> Map.put(:photo, other.photo && other.photo.bytes)
        end)
    }
  end

  defp call_one(socket, item, form) do
    %{current_team: team, current_user: user, member: member, checklist: checklist} =
      socket.assigns

    case SaveCheck.call(team, item, member, user, form, DateTime.utc_now()) do
      {:ok, _check, not_sent} ->
        socket
        |> saved_flash(not_sent)
        |> push_navigate(to: after_save(socket.assigns))

      {:error, reason} ->
        refused(socket, reason, checklist)
    end
  end

  defp after_save(%{current_team: team, inside_next: id, own_check: own_check})
       when is_integer(id),
       do: ~p"/teams/#{team}/equipment/#{id}/checks/new?#{[checklist: own_check[id]]}"

  defp after_save(%{current_team: team, item: item}),
    do: ~p"/teams/#{team}/equipment/#{item.id}/checks"

  defp saved_flash(socket, not_sent) do
    %{current_team: team, item: item} = socket.assigns

    case not_sent_words(not_sent, item, team) do
      [] ->
        put_flash(socket, :info, "Check saved.")

      [first | rest] ->
        put_flash(socket, :error, Enum.join(["Check saved, but #{first}" | rest], " "))
    end
  end

  defp not_sent_words(not_sent, item, team) do
    [
      not_sent.status && "#{item.title} wasn't taken out of service. #{not_sent.status}",
      not_sent.labels &&
        "the new labels were not sent to #{D4H.service_name(team)}. #{not_sent.labels}",
      not_sent.photos != [] &&
        "SAR Duty could not keep the photo of #{Format.and_list(not_sent.photos)}."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.with_index()
    |> Enum.map(fn {words, i} -> if i == 0, do: words, else: capitalize_first(words) end)
  end

  defp capitalize_first(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  defp save_several(socket) do
    %{checklist: checklist, entries: entries} = socket.assigns
    read = Enum.map(entries, &{&1, read(&1, checklist)})

    if Enum.any?(read, &match?({_entry, {:error, _errors}}, &1)) do
      {:noreply, show_errors(socket, read)}
    else
      %{current_team: team} = socket.assigns

      case SaveCheck.ready(team, checklist.id, checklist.updated_at) do
        :ok -> {:noreply, save_each(socket, read)}
        {:error, reason} -> {:noreply, refused(socket, reason, checklist)}
      end
    end
  end

  defp show_errors(socket, read) do
    entries =
      Enum.map(read, fn
        {entry, {:error, errors}} -> %{entry | errors: errors, message: nil}
        {entry, {:ok, _form}} -> %{entry | errors: %{}, message: nil}
      end)

    failed = for {entry, {:error, _}} <- read, do: entry.item.id

    assign(socket,
      entries: entries,
      opened: MapSet.union(socket.assigns.opened, MapSet.new(failed))
    )
  end

  defp save_each(socket, read) do
    {saved, failed} =
      read
      |> Enum.map(&call_each(socket.assigns, &1))
      |> Enum.split_with(&match?({_entry, {:ok, _check, _not_taken}}, &1))

    socket = put_saved(socket, saved)

    if failed == [] do
      push_navigate(socket, to: ~p"/teams/#{socket.assigns.current_team}/checks?view=yours")
    else
      failed = Enum.map(failed, &failed_entry(&1, socket.assigns.checklist))

      assign(socket,
        entries: failed,
        opened: MapSet.union(socket.assigns.opened, MapSet.new(failed, & &1.item.id)),
        picture: nil
      )
    end
  end

  defp call_each(assigns, {entry, {:ok, form}}) do
    %{current_team: team, current_user: user, member: member} = assigns
    {entry, SaveCheck.call(team, entry.item, member, user, form, DateTime.utc_now())}
  end

  defp put_saved(socket, []), do: socket

  defp put_saved(socket, saved) do
    count = saved |> length() |> Format.count(one: "Saved 1 check.", many: "Saved %d checks.")

    not_taken =
      for {entry, {:ok, _check, %{status: error}}} <- saved,
          error != nil,
          do: "#{entry.item.title} wasn't taken out of service. #{error}"

    kind = if not_taken == [], do: :info, else: :error
    put_flash(socket, kind, Enum.join([count | not_taken], " "))
  end

  defp failed_entry({entry, {:error, reason}}, checklist),
    do: failed_entry(entry, reason, checklist)

  defp failed_entry(_entry, :off, _checklist), do: raise(Web.Status.NotFound)

  defp failed_entry(entry, :not_covered, checklist),
    do: %{entry | message: "#{checklist.name} no longer covers #{entry.item.title}."}

  defp failed_entry(entry, :changed, checklist),
    do: %{entry | message: changed_text(checklist)}

  defp failed_entry(entry, {:closed, keys}, _checklist) do
    fresh = entry(entry.item, entry.answers)

    %{
      entry
      | problems: fresh.problems,
        shown: fresh.shown,
        closed_keys: MapSet.new(keys),
        errors: %{},
        message: nil
    }
  end

  defp changed_text(checklist),
    do: "#{checklist.name} changed while you had it open. Check its lines and save again."

  defp refused(_socket, :off, _checklist), do: raise(Web.Status.NotFound)

  defp refused(socket, :not_covered, checklist) do
    item = Repo.reload(socket.assigns.item) || raise(Web.Status.NotFound)

    socket
    |> assign(item: item)
    |> load_checklists(nil)
    |> put_flash(:error, "#{checklist.name} no longer covers #{item.title}.")
  end

  defp refused(socket, :changed, checklist) do
    socket
    |> assign(checklist: Checklist.get(socket.assigns.current_team, checklist.id))
    |> update(:entries, fn entries -> Enum.map(entries, &%{&1 | errors: %{}}) end)
    |> put_flash(:error, changed_text(checklist))
  end

  defp refused(socket, :contents_changed, _checklist) do
    item = socket.assigns.item

    socket
    |> load_contents()
    |> update(:entries, fn entries -> Enum.map(entries, &%{&1 | errors: %{}}) end)
    |> put_flash(
      :error,
      "What #{D4H.service_name(socket.assigns.current_team)} says is in #{item.title} changed while you had it open. Check its lines and save again."
    )
  end

  defp refused(socket, {:taken, code, holder}, _checklist) do
    key = EquipmentItem.code_key(code)
    taken? = &(EquipmentItem.code_key(&1) == key)

    socket
    |> update(:labels, &Map.reject(&1, fn {_id, label} -> taken?.(label) end))
    |> update(:extras, &Enum.map(&1, fn extra -> drop_label(extra, taken?) end))
    |> put_flash(:error, "#{EquipmentItem.code_taken_text(holder)} Scan another label.")
  end

  defp refused(socket, {:closed, keys}, _checklist) do
    update_entry(socket, socket.assigns.item.id, fn entry ->
      failed_entry(entry, {:closed, keys}, nil)
    end)
  end

  defp drop_label(%{kind: :not_in_d4h, barcode: code} = extra, taken?),
    do: if(taken?.(code), do: %{extra | barcode: nil}, else: extra)

  defp drop_label(extra, _taken?), do: extra

  def render(assigns) do
    assigns = assign(assigns, :own, Enum.find(assigns.entries, &(&1.item.id == assigns.item.id)))

    ~H"""
    <.breadcrumbs>
      <:item label="Equipment" path={@team_admin? && ~p"/teams/#{@current_team}/equipment"} />
      <:item label={@item.title} path={~p"/teams/#{@current_team}/equipment/#{@item.id}"} />
      <:item label="Checks" path={~p"/teams/#{@current_team}/equipment/#{@item.id}/checks"} />
    </.breadcrumbs>
    <h1 class="title">{@page_title}</h1>
    <p :if={@place != ""} id="check-place" class="lead">{@place}</p>

    <p :if={@checklist == nil} id="no-checklist" class="hint">
      No checklist covers {@item.title}.
      <.a navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}"}>Open {@item.title}</.a>
    </p>

    <.banner
      :if={@checklist && !@several? && @own.problems != []}
      id="open-problems"
      kind={:warning}
      title={Format.count(length(@own.problems), one: "1 open problem", many: "%d open problems")}
    >
      <p :for={problem <- @own.problems} id={"open-problem-#{problem.id}"}>
        {problem_words(problem)} {found(problem, @current_team, @today)}
      </p>
    </.banner>

    <div :if={@checklist}>
      <form :if={!@several?} id="checklist-pick" phx-change="pick" phx-submit="pick">
        <.input
          type="select"
          name="checklist_id"
          id="check_checklist"
          label="Checklist"
          value={@checklist.id}
          options={Enum.map(@checklists, &{&1.name, &1.id})}
        >
          {CheckText.due_words(@due[@checklist.id], @checklist, @today)}
        </.input>
      </form>
      <div :if={@several?} id="check-checklist-name" class="mb-6">
        <p class="label">Checklist</p>
        <p>{@checklist.name}</p>
      </div>

      <div
        :if={@member && @checklist.contents}
        id="check-barcodes"
        class="hidden pointer-coarse:block mb-6"
      >
        <.qr_scanner
          id="check-barcode-scanner"
          label="Scan barcodes"
          reader={:barcode}
          variant={:secondary}
          data-continuous
        >
          <:result :if={@picture} kind={@picture.kind}>
            <p class="scanner-result-title">{@picture.text}</p>
          </:result>
        </.qr_scanner>
        <p :if={@scan_failed} id="scan-failed" class="text-danger-text mt-2">
          The camera did not start. Allow camera access.
        </p>
      </div>

      <div
        :if={@member && !@checklist.contents}
        id="check-several"
        class="hidden pointer-coarse:block mb-6"
      >
        <.qr_scanner
          id="check-scanner"
          label="Check several"
          variant={:secondary}
          hint="Hold the sticker in the square."
          data-continuous
        >
          <:result :if={@picture} kind={@picture.kind}>
            <p class="scanner-result-title">{@picture.text}</p>
          </:result>
        </.qr_scanner>
        <p :if={@scan_failed} id="scan-failed" class="text-danger-text mt-2">
          The camera did not start. Allow camera access.
        </p>
      </div>

      <.form for={%{}} id="check-form" phx-change="validate" phx-submit="save">
        <div :if={!@several?}>
          <.readings
            entry={@own}
            checklist={@checklist}
            own={@item}
            team={@current_team}
            today={@today}
          />

          <.button
            id="check-all-ok"
            type="button"
            size={:sm}
            class="mb-6"
            phx-click="all-ok"
          >
            {if @checklist.contents, do: "All here", else: "All OK"}
          </.button>

          <section :if={@checklist.contents} id="check-contents" class="mb-6">
            <h2 class="subheading">What {D4H.service_name(@current_team)} says is inside</h2>
            <p class="hint mb-4">{contents_hint(@contents, @item)}</p>
            <.contents_line
              :for={inside <- @contents}
              inside={inside}
              entry={@own}
              owner={@item}
              count={@inside[inside.id]}
              own_check?={is_map_key(@own_check, inside.id)}
              scanned?={MapSet.member?(@scanned, inside.id)}
              label={@labels[inside.id]}
              labeling?={@labeling == inside.id}
              inside_next?={@inside_next == inside.id}
              fixes?={@member != nil}
              team={@current_team}
              today={@today}
            />
          </section>

          <section :if={@checklist.contents and @extras != []} id="check-also" class="mb-6">
            <h2 class="subheading">Also here</h2>
            <p class="hint mb-4">
              Here, but not on {D4H.service_name(@current_team)}’s list. A team admin sorts them out from Problems.
            </p>
            <div :for={extra <- @extras} id={"check-also-#{extra.key}"} class="mb-4">
              <p class="label mb-1">{extra_title(extra)}</p>
              <p id={"check-also-#{extra.key}-about"} class="hint">
                {extra_words(extra, @current_team)}
              </p>
              <div class="flex gap-2 mt-2">
                <.button
                  :if={extra.kind == :not_in_d4h}
                  id={"check-also-#{extra.key}-change"}
                  type="button"
                  size={:sm}
                  phx-click="change-extra"
                  phx-value-key={extra.key}
                >
                  Change
                </.button>
                <.button
                  id={"check-also-#{extra.key}-remove"}
                  type="button"
                  size={:sm}
                  phx-click="remove-extra"
                  phx-value-key={extra.key}
                >
                  Remove
                </.button>
              </div>
            </div>
          </section>

          <.button
            :if={(@checklist.contents and @member) && !@something}
            id="check-something-open"
            type="button"
            size={:sm}
            class="mb-6"
            phx-click="something"
          >
            Something else is here
          </.button>

          <section :if={@checklist.contents and @something} id="check-something" class="mb-6">
            <h2 class="subheading">Something else is here</h2>
            <p class="hint mb-4">
              For an item {D4H.service_name(@current_team)} doesn’t have. A team admin adds it.
            </p>
            <.error :if={@something.errors[:open]} id="check-something-open-error">
              {@something.errors[:open]}
            </.error>
            <.input
              type="text"
              name="something[title]"
              id="something_title"
              label="Name"
              value={@something.title}
              errors={List.wrap(@something.errors[:title])}
            />
            <.file_drop
              id="something-photo"
              upload={@uploads.photo}
              label="Photo (optional)"
              kinds="a photo"
              button="Add photo"
              errors={List.wrap(@something.errors[:photo])}
            >
              <:current :if={@something.photo}>
                <div id="something-photo-kept" class="media">
                  <img
                    src={"data:image/jpeg;base64," <> @something.photo.thumb}
                    alt=""
                    class="file-drop-thumb"
                  />
                  <.a href="#" phx-click="remove-photo">Remove photo</.a>
                </div>
              </:current>
            </.file_drop>
            <.input
              type="text"
              name="something[barcode]"
              id="something_barcode"
              label="Label (optional)"
              value={@something.barcode}
              errors={List.wrap(@something.errors[:barcode])}
            >
              Scan a new label, or type its code.
            </.input>
            <.input
              type="text"
              name="something[note]"
              id="something_note"
              label="Note (optional)"
              value={@something.note}
            />
            <div class="flex gap-2">
              <.button id="check-something-add" type="button" size={:sm} phx-click="something-add">
                Add
              </.button>
              <.button
                id="check-something-cancel"
                type="button"
                size={:sm}
                phx-click="something-cancel"
              >
                Cancel
              </.button>
            </div>
          </section>

          <.lines entry={@own} checklist={@checklist} own={@item} team={@current_team} today={@today} />
        </div>

        <div :if={@several?} id="check-list">
          <div
            :for={entry <- @entries}
            id={"check-item-#{entry.item.id}"}
            class={["mb-6", entry.message && "field-error"]}
          >
            <div class="flex items-center gap-2">
              <button
                type="button"
                id={"check-item-#{entry.item.id}-open"}
                class="action flex-1 text-left"
                aria-expanded={to_string(MapSet.member?(@opened, entry.item.id))}
                phx-click="toggle"
                phx-value-id={entry.item.id}
              >
                <span class="font-semibold">{entry.item.title}</span>
                <span id={"check-item-#{entry.item.id}-result"} class="hint">
                  {result_words(entry)}
                </span>
              </button>
              <.button
                :if={entry.item.id != @item.id}
                id={"check-item-#{entry.item.id}-remove"}
                type="button"
                size={:sm}
                variant={:secondary}
                phx-click="remove"
                phx-value-id={entry.item.id}
              >
                Remove
              </.button>
            </div>
            <.error :if={entry.message} id={"check-item-#{entry.item.id}-message"}>
              {entry.message}
            </.error>
            <div class="mt-2">
              <.readings
                entry={entry}
                checklist={@checklist}
                own={@item}
                team={@current_team}
                today={@today}
              />
            </div>
            <div :if={MapSet.member?(@opened, entry.item.id)} class="mt-2">
              <.lines
                entry={entry}
                checklist={@checklist}
                own={@item}
                team={@current_team}
                today={@today}
              />
            </div>
          </div>
        </div>

        <p :if={!@member} id="check-no-member" class="hint">Only members of this team save checks.</p>
        <.form_actions>
          <.button
            :if={@member}
            id="check-save"
            variant={:success}
            disabled={@viewing_as != nil}
            phx-disable-with="Saving…"
          >
            {if @several?, do: "Save checks", else: "Save check"}
          </.button>
          <.button
            id="check-cancel"
            navigate={~p"/teams/#{@current_team}/equipment/#{@item.id}/checks"}
          >
            Cancel
          </.button>
        </.form_actions>
      </.form>
    </div>
    """
  end

  defp result_words(entry) do
    problems = Enum.count(entry.answers, fn {_key, answer} -> answer == "problem" end)

    if problems == 0,
      do: "All OK",
      else: Format.count(problems, one: "1 problem", many: "%d problems")
  end

  defp ids(entry, own) do
    if entry.item.id == own.id,
      do: %{dash: "check", under: "check", name: & &1},
      else: %{
        dash: "check-#{entry.item.id}",
        under: "check_#{entry.item.id}",
        name: &"several[#{entry.item.id}][#{&1}]"
      }
  end

  attr :entry, :map, required: true
  attr :checklist, :map, required: true
  attr :own, :map, required: true
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp readings(assigns) do
    assigns = assign(assigns, :ids, ids(assigns.entry, assigns.own))

    ~H"""
    <.input
      :for={{name, i} <- Enum.with_index(@checklist.readings)}
      type="text"
      inputmode="decimal"
      name={@ids.name.("readings") <> "[#{i}]"}
      id={"#{@ids.under}_reading_#{i}"}
      label={name}
      value={@entry.readings["#{i}"]}
      errors={List.wrap(@entry.errors[{:reading, name}])}
    >
      {last_reading(@entry.last_readings, name, @team, @today)}
    </.input>
    """
  end

  attr :entry, :map, required: true
  attr :checklist, :map, required: true
  attr :own, :map, required: true
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp lines(assigns) do
    assigns = assign(assigns, :ids, ids(assigns.entry, assigns.own))

    ~H"""
    <div :for={{heading, lines} <- sections(@checklist)} class="mb-6">
      <h2 :if={heading} class="subheading">{heading}</h2>
      <.check_line
        :for={{line, i} <- lines}
        line={line}
        i={i}
        ids={@ids}
        answer={@entry.answers[Checklist.line_key(line)]}
        note={@entry.notes["#{i}"]}
        out?={@entry.outs["#{i}"] == "true"}
        item={@entry.item}
        problem={@entry.shown[Checklist.line_key(line)]}
        closed?={MapSet.member?(@entry.closed_keys, Checklist.line_key(line))}
        error={@entry.errors[{:line, Checklist.line_key(line)}]}
        team={@team}
        today={@today}
      />
    </div>
    """
  end

  attr :line, :string, required: true
  attr :i, :integer, required: true
  attr :ids, :map, required: true
  attr :answer, :string, default: nil
  attr :note, :string, default: nil
  attr :out?, :boolean, default: false
  attr :item, :map, required: true
  attr :problem, :any, default: nil, doc: "the open problem on the line the page showed"
  attr :closed?, :boolean, default: false
  attr :error, :string, default: nil
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp check_line(assigns) do
    assigns = assign(assigns, :key, Checklist.line_key(assigns.line))

    ~H"""
    <fieldset id={"#{@ids.dash}-line-#{@i}"} class={["mb-4", @error && "field-error"]}>
      <legend class="label mb-1">{@line}</legend>
      <p :if={@problem} class="hint">
        Open since {day(@problem.inserted_at, @team, @today)}: {@problem.note}
      </p>
      <.error :if={@error}>{@error}</.error>
      <div class="flex gap-2" role="group" aria-label={@line}>
        <.button
          :for={{label, value} <- [{"OK", "ok"}, {"Problem", "problem"}, {"Skip", "skip"}]}
          id={"#{@ids.dash}-line-#{@i}-#{value}"}
          type="button"
          size={:sm}
          variant={pressed_variant(@answer, value)}
          aria-pressed={to_string(@answer == value)}
          phx-click="answer"
          phx-value-key={@key}
          phx-value-answer={value}
          phx-value-item={@item.id}
        >
          {label}
        </.button>
      </div>
      <div :if={@closed?} class="mt-2">
        <.error id={"#{@ids.dash}-line-#{@i}-closed"}>
          Marked fixed after you opened this check. If it's still wrong, say what's wrong and save again.
        </.error>
      </div>
      <p :if={@answer == "problem" and @problem} id={"#{@ids.dash}-line-#{@i}-same"} class="hint mt-2">
        The same problem as {day(@problem.inserted_at, @team, @today)}, so it isn't added twice.
      </p>
      <div :if={@answer == "problem"} class="mt-2">
        <.input
          :if={!@problem}
          type="text"
          name={@ids.name.("notes") <> "[#{@i}]"}
          id={"#{@ids.under}_note_#{@i}"}
          label="What's wrong"
          value={@note}
        />
        <.input
          type="checkbox"
          name={@ids.name.("out") <> "[#{@i}]"}
          id={"#{@ids.under}_out_#{@i}"}
          label={"Take #{@item.title} out of service"}
          checked={@out?}
        >
          It shows Unserviceable until a team admin returns it to service.
        </.input>
      </div>
    </fieldset>
    """
  end

  attr :inside, :map, required: true
  attr :entry, :map, required: true
  attr :owner, :map, required: true
  attr :count, :integer, default: nil
  attr :own_check?, :boolean, default: false
  attr :scanned?, :boolean, default: false
  attr :label, :string, default: nil, doc: "its new label, sent when the check saves"
  attr :labeling?, :boolean, default: false, doc: "whether the next scan is its label"
  attr :inside_next?, :boolean, default: false
  attr :fixes?, :boolean, default: false, doc: "whether the reader can label and check inside"
  attr :team, :map, required: true
  attr :today, :any, required: true

  defp contents_line(assigns) do
    key = {:item, assigns.inside.id}
    id = assigns.inside.id

    assigns =
      assign(assigns,
        answer: assigns.entry.answers[key],
        problem: assigns.entry.shown[key],
        closed?: MapSet.member?(assigns.entry.closed_keys, key),
        error: assigns.entry.errors[{:line, key}],
        note: assigns.entry.contents_notes["#{id}"],
        out?: assigns.entry.contents_outs["#{id}"] == "true"
      )

    ~H"""
    <fieldset id={"check-inside-#{@inside.id}"} class={["mb-4", @error && "field-error"]}>
      <legend class="label mb-1">{@inside.title}</legend>
      <p id={"check-inside-#{@inside.id}-about"} class="hint">
        {inside_words(@inside, @label, @count, @own_check?, @scanned?, @team)}
      </p>
      <p :if={@problem} class="hint">
        Missing since {day(@problem.inserted_at, @team, @today)}{if @problem.note != "",
          do: ": #{@problem.note}"}
      </p>
      <.error :if={@error}>{@error}</.error>
      <div class="flex gap-2" role="group" aria-label={@inside.title}>
        <.button
          :for={{label, value} <- [{"Here", "here"}, {"Missing", "missing"}]}
          id={"check-inside-#{@inside.id}-#{value}"}
          type="button"
          size={:sm}
          variant={pressed_variant(@answer, value)}
          aria-pressed={to_string(@answer == value)}
          phx-click="answer"
          phx-value-contents={@inside.id}
          phx-value-answer={value}
        >
          {label}
        </.button>
      </div>
      <div :if={@fixes? and (@own_check? or no_barcode?(@inside))} class="flex gap-2 mt-2">
        <.button
          :if={@own_check?}
          id={"check-inside-#{@inside.id}-next"}
          type="button"
          size={:sm}
          variant={if @inside_next?, do: :primary, else: :default}
          aria-pressed={to_string(@inside_next?)}
          phx-click="inside-next"
          phx-value-id={@inside.id}
        >
          Check inside next
        </.button>
        <.button
          :if={no_barcode?(@inside) and !@label}
          id={"check-inside-#{@inside.id}-label"}
          type="button"
          size={:sm}
          variant={if @labeling?, do: :primary, else: :default}
          aria-pressed={to_string(@labeling?)}
          phx-click="label"
          phx-value-id={@inside.id}
        >
          Add label
        </.button>
        <.button
          :if={@label}
          id={"check-inside-#{@inside.id}-undo-label"}
          type="button"
          size={:sm}
          phx-click="undo-label"
          phx-value-id={@inside.id}
        >
          Undo label
        </.button>
      </div>
      <p :if={@labeling?} id={"check-inside-#{@inside.id}-labeling"} class="hint mt-2">
        Scan its new label.
      </p>
      <p :if={@inside_next?} id={"check-inside-#{@inside.id}-next-hint"} class="hint mt-2">
        Its own check opens when you save this one.
      </p>
      <div :if={@closed?} class="mt-2">
        <.error id={"check-inside-#{@inside.id}-closed"}>
          Marked fixed after you opened this check. If it's still missing, save again.
        </.error>
      </div>
      <p
        :if={@answer == "missing" and @problem}
        id={"check-inside-#{@inside.id}-same"}
        class="hint mt-2"
      >
        The same problem as {day(@problem.inserted_at, @team, @today)}, so it isn't added twice.
      </p>
      <div :if={@answer == "missing"} class="mt-2">
        <.input
          :if={!@problem}
          type="text"
          name={"contents_notes[#{@inside.id}]"}
          id={"check_inside_note_#{@inside.id}"}
          label="Where it was last (optional)"
          value={@note}
        />
        <.input
          type="checkbox"
          name={"contents_out[#{@inside.id}]"}
          id={"check_inside_out_#{@inside.id}"}
          label={"Take #{@owner.title} out of service"}
          checked={@out?}
        >
          It shows Unserviceable until a team admin returns it to service.
        </.input>
      </div>
    </fieldset>
    """
  end

  defp contents_hint([], item), do: "Nothing is inside #{item.title}."

  defp contents_hint(contents, _item) do
    contents
    |> length()
    |> Format.count(one: "1 item. ", many: "%d items. ")
    |> Kernel.<>("Scan a barcode or tap Here.")
  end

  defp no_barcode?(item), do: item.barcode in [nil, ""]

  defp inside_words(inside, label, count, own_check?, scanned?, team) do
    code =
      cond do
        label -> "#{label} · New label, sent to #{D4H.service_name(team)} when you save"
        no_barcode?(inside) -> "No barcode"
        true -> inside.barcode
      end

    count_words =
      cond do
        count && own_check? ->
          Format.count(count,
            one: "1 item inside, on its own check",
            many: "%d items inside, on its own check"
          )

        count ->
          Format.count(count, one: "1 item inside", many: "%d items inside")

        true ->
          nil
      end

    [code, count_words, scanned? && "Scanned"]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp extra_title(%{kind: :also_here, item: item}), do: item.title
  defp extra_title(%{title: title}), do: title

  defp extra_words(%{kind: :also_here, item: item}, team) do
    [
      if(!no_barcode?(item), do: item.barcode),
      "#{D4H.service_name(team)} has it #{CheckText.where_it_is(item)}"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp extra_words(%{kind: :not_in_d4h} = extra, team) do
    ["Not in #{D4H.service_name(team)}", extra.barcode, extra.photo && "1 photo"]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp problem_words(problem) do
    if EquipmentProblem.kind(problem) == :line,
      do: sentence(problem.note),
      else:
        [problem.line_text, problem.note]
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.map_join(" ", &sentence/1)
  end

  defp pressed_variant("missing", "missing"), do: :danger
  defp pressed_variant("problem", "problem"), do: :danger
  defp pressed_variant(value, value), do: :primary
  defp pressed_variant(_answer, _value), do: :default

  defp sections(checklist) do
    checklist
    |> Checklist.sections()
    |> Enum.map_reduce(0, fn {heading, lines}, i ->
      {{heading, Enum.with_index(lines, i)}, i + length(lines)}
    end)
    |> elem(0)
  end

  defp last_reading(last, name, team, today) do
    with %{value: value, at: at} <- last[Checklist.line_key(name)],
         do: "Last: #{CheckText.reading(value)} on #{day(at, team, today)}."
  end

  defp found(%{check: %{member: %{name: name}}} = problem, team, today),
    do: "#{name} found it on #{day(problem.inserted_at, team, today)}."

  defp found(problem, team, today), do: "Found on #{day(problem.inserted_at, team, today)}."

  defp day(at, team, today),
    do: at |> Service.Period.today(team.timezone) |> Format.day_in_year(today)

  defp sentence(text) do
    if String.ends_with?(text, [".", "!", "?"]), do: text, else: text <> "."
  end
end
