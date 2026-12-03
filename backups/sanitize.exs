# cspell:ignore Exqlite phash southfrasersar -- the SQLite driver, the Erlang hash, SFSAR's subdomain
# Turns a production snapshot into a dev database with personal data replaced by
# realistic fakes. Run with `mise run sanitize <backup>`, where <backup> is a
# data_backup_*.tar.gz.age from bin/prod backup (needs AGE_IDENTITY, the path to the backup
# identity file) or a plain .db file. Writes db/sarduty_dev.db, keeping the old one
# beside it. No network, no AI: the same snapshot gives the same fakes every run, but
# for home points, which move at random so they can't be worked back.
#
# Admins, and members who share an email or a name with an admin's member row, stay
# real. Teams in @keep_teams keep their name. Everything else that identifies a person
# is replaced, and a final scan refuses to write the result if any real name, email,
# phone, or address is left.

defmodule Sanitize do
  @keep_teams ["southfrasersar"]

  # cspell:disable -- made-up names and places, not words
  @first_names ~w(Aiden Alexis Amara Ben Blake Carmen Chloe Colin Dana Declan Elena Ethan
    Fiona Gavin Grace Hannah Harjit Ian Isla Jasmine Jordan Kai Keira Liam Lucas Maya
    Megan Mei Nadia Noah Owen Paige Priya Quinn Rachel Riley Ryan Sanjay Sara Sean Simran
    Tara Tessa Theo Victor Wes Wyatt Yuki Zoe Avery Morgan Rowan Logan Nolan Ivy Ella)
  @last_names ~w(Abbott Bains Barnes Bishop Brooks Campbell Chan Chen Clarke Dawson Dhaliwal
    Doyle Ellis Fraser Gill Grant Hayes Henderson Ito Jensen Kaur Kim Lam Larsen MacLeod
    McKay Mercer Morrison Nguyen Novak Olsen Park Patel Pearson Quinlan Reid Ross Sandhu
    Sato Schmidt Sinclair Stewart Tanaka Thompson Tran Walsh Wong Young Zhang Lindqvist
    Okafor Rasmussen Thibault Gauthier Haddad)
  @places [
    "Cedar Ridge",
    "Elk Hollow",
    "Raven Bay",
    "Stony Point",
    "Willow Flats",
    "Bear Pass",
    "Silver Inlet",
    "Fir Hollow",
    "Otter Point",
    "Eagle Bluff",
    "Lynx Ridge",
    "Heron Bay",
    "Copper Canyon",
    "Spruce Hill",
    "Glacier Gap",
    "Cougar Creek",
    "Misty Shore",
    "Timber Bend",
    "Kestrel Lake",
    "Larch Valley",
    "Osprey Point",
    "Quartz Hill",
    "Marten Falls",
    "Hemlock Cove",
    "Bighorn Flats",
    "Juniper Bluff",
    "Coldwater Gap",
    "Tamarack Lake",
    "Wolf Sound",
    "Ptarmigan Ridge"
  ]
  # cspell:enable
  @streets ~w(Cedar Maple Birch Alder Spruce Hemlock Willow Aspen Poplar Laurel Elm Oak
    Fir Pine Juniper Arbutus Dogwood Holly Ridge Lakeview Mountain River Valley Park)
  @street_kinds ~w(Street Avenue Road Drive Crescent Place Way Court Lane)
  @team_suffixes [
    "Ground Search and Rescue",
    "Search and Rescue",
    "Search & Rescue",
    "GSAR",
    "SAR",
    "Rescue",
    "Board"
  ]
  @area_codes %{"BC" => "604", "AB" => "403", "ON" => "416", "NB" => "506", "NS" => "902"}
  @incident_titles [
    "Overdue hiker",
    "Injured hiker on trail",
    "Lost snowshoers",
    "Stranded climbers",
    "Missing person search",
    "Injured mountain biker",
    "Overdue skiers in backcountry",
    "Swiftwater rescue",
    "Lost hunter",
    "Medical call on trail",
    "Night search for lost youth",
    "Evidence search assist",
    "Fallen hiker in gully",
    "Stranded boaters"
  ]

  def run([input | rest]) do
    output = List.first(rest) || "db/sarduty_dev.db"
    tmp = Path.join(System.tmp_dir!(), "sarduty-sanitize-#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    try do
      db = extract(input, tmp)
      {:ok, _} = App.Vault.start_link([])
      {:ok, conn} = Exqlite.Sqlite3.open(db)
      sanitize(conn)
      :ok = Exqlite.Sqlite3.execute(conn, "VACUUM")
      :ok = Exqlite.Sqlite3.close(conn)
      install(db, output)
    after
      File.rm_rf!(tmp)
    end
  end

  def run(_args) do
    IO.puts("Usage: mise run sanitize <data_backup_*.tar.gz.age | file.db> [output.db]")
    System.halt(1)
  end

  defp extract(input, tmp) do
    db = Path.join(tmp, "prod.db")

    if String.ends_with?(input, ".age") do
      identity =
        System.get_env("AGE_IDENTITY") || raise "Set AGE_IDENTITY to the backup identity file."

      cmd = "age -d -i #{q(identity)} #{q(input)} | tar xz -C #{q(tmp)} tmp/backup.db"
      {_, 0} = System.cmd("sh", ["-c", cmd], into: IO.stream())
      File.rename!(Path.join(tmp, "tmp/backup.db"), db)
    else
      File.cp!(input, db)
    end

    db
  end

  defp q(path), do: "'" <> String.replace(path, "'", "'\\''") <> "'"

  defp install(db, output) do
    if File.exists?(output) do
      {busy, _} = System.cmd("lsof", [output], stderr_to_stdout: true)
      if busy != "", do: raise("#{output} is open. Stop the dev server first.")
      stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%d-%H%M")
      backup = String.replace_suffix(output, ".db", ".before-sanitize-#{stamp}.db")
      File.rename!(output, backup)
      IO.puts("Kept the old database at #{backup}")
    end

    for suffix <- ["-wal", "-shm"], do: File.rm(output <> suffix)
    File.cp!(db, output)
    IO.puts("Wrote #{output}")
  end

  # ---- The sanitizing

  defp sanitize(conn) do
    exec(conn, "BEGIN")

    admins = rows(conn, "SELECT lower(email) FROM users WHERE is_admin") |> Enum.map(&hd/1)
    members = rows(conn, "SELECT id, team_id, name, email, phone, address FROM members")

    teams =
      rows(conn, """
      SELECT id, name, subdomain, mailing_address, authorized_by_name, authorized_by_phone,
        authorized_by_email FROM teams
      """)

    kept_names =
      for [_, _, name, email | _] <- members,
          email && String.downcase(email) in admins,
          into: MapSet.new(),
          do: name

    kept? = fn [_, _, name, email | _] ->
      (email && String.downcase(email) in admins) || MapSet.member?(kept_names, name)
    end

    teams = fake_teams(teams, kept_names)
    team_by_id = Map.new(teams, &{&1.id, &1})
    people = fake_people(members, kept?, team_by_id)
    emails = fake_emails(conn, people, admins)
    contacts = fake_contacts(conn, team_by_id, kept_names)

    replacements = replacements(people, teams, emails, contacts)
    scrub = fn text -> scrub(text, replacements) end

    for p <- people, not p.kept? do
      exec(conn, "UPDATE members SET name = ?, email = ?, phone = ?, address = ? WHERE id = ?", [
        p.fake_name,
        p.email && Map.fetch!(emails, String.downcase(p.email)),
        p.fake_phone,
        p.fake_address,
        p.id
      ])
    end

    for [id, position, ref_id] <- rows(conn, "SELECT id, position, ref_id FROM members") do
      exec(conn, "UPDATE members SET position = ?, ref_id = ? WHERE id = ?", [
        scrub.(position),
        scrub.(ref_id),
        id
      ])
    end

    for t <- teams do
      exec(
        conn,
        """
        UPDATE teams SET name = ?, subdomain = ?, mailing_address = ?, authorized_by_name = ?,
          authorized_by_phone = ?, authorized_by_email = ?, d4h_access_key = NULL,
          d4h_refresh_result = NULL WHERE id = ?
        """,
        [
          t.fake_name,
          t.fake_subdomain,
          t.fake_mailing_address,
          t.fake_authorized_by,
          t.fake_authorized_by_phone,
          t.fake_authorized_by_email,
          t.id
        ]
      )
    end

    exec(
      conn,
      "UPDATE teams SET d4h_access_key_owner = NULL WHERE d4h_access_key_owner IS NOT NULL"
    )

    for [id, email] <- rows(conn, "SELECT id, email FROM users") do
      exec(conn, "UPDATE users SET email = ? WHERE id = ?", [
        Map.fetch!(emails, String.downcase(email)),
        id
      ])
    end

    exec(conn, "DELETE FROM users_tokens")
    exec(conn, "UPDATE events SET email_or_phone = NULL")
    exec(conn, "DELETE FROM oban_jobs")
    exec(conn, "DELETE FROM pass_registrations")

    # A backup from before #1132 still has this table.
    if "team_login_grants" in tables(conn) do
      for [id, email, reason] <- rows(conn, "SELECT id, email, reason FROM team_login_grants") do
        exec(conn, "UPDATE team_login_grants SET email = ?, reason = ? WHERE id = ?", [
          Map.get(emails, String.downcase(email), fake_email_for(email)),
          scrub.(reason),
          id
        ])
      end
    end

    for [id, reason, error] <-
          rows(conn, "SELECT id, reason, error FROM group_membership_changes") do
      exec(conn, "UPDATE group_membership_changes SET reason = ?, error = ? WHERE id = ?", [
        scrub.(reason),
        scrub.(error),
        id
      ])
    end

    for [id] <- rows(conn, "SELECT id FROM member_cards") do
      token = App.Vault.encrypt!(Base.encode64(:crypto.strong_rand_bytes(24))) |> Base.encode64()

      exec(conn, "UPDATE member_cards SET code = ?, authentication_token = ? WHERE id = ?", [
        App.Model.MemberCard.generate_code(),
        token,
        id
      ])
    end

    rows(conn, "SELECT id, name FROM organizations")
    |> Enum.reduce(MapSet.new(), fn [id, name], used ->
      place = unused_place({:organization, name}, used)

      exec(
        conn,
        "UPDATE organizations SET name = ?, short_name = ?, slug = ?, website = NULL, logo_at = NULL WHERE id = ?",
        ["#{place} SAR Association", initials(place) <> "SARA", slug(place) <> "sara", id]
      )

      MapSet.put(used, place)
    end)

    for [id, member_id] <- rows(conn, "SELECT id, member_id FROM member_cards") do
      exec(conn, "UPDATE member_cards SET serial_number = ? WHERE id = ?", [
        "member-#{member_id}",
        id
      ])
    end

    for table <- ~w(certificate_files outbox_attachments outbox_messages route_distances),
        do: exec(conn, ~s(DELETE FROM "#{table}"))

    sanitize_contacts(conn, team_by_id, scrub)
    sanitize_homes(conn, people)
    sanitize_activities(conn, team_by_id, scrub)
    sanitize_published_pdfs(conn, scrub)
    scrub_columns(conn, scrub)
    check_for_leaks(conn, people, teams, emails, contacts)

    exec(conn, "COMMIT")
  end

  defp fake_teams(teams, kept_names) do
    {teams, _used} =
      Enum.map_reduce(teams, MapSet.new(), fn [
                                                id,
                                                name,
                                                subdomain,
                                                address,
                                                authorized_by,
                                                signer_phone,
                                                signer_email
                                              ],
                                              used ->
        place = unused_place({:team, id}, used)
        province = province(address)
        kept? = subdomain in @keep_teams
        suffix = Enum.find(@team_suffixes, "Search and Rescue", &String.contains?(name, &1))

        kept_signer? =
          kept? and is_binary(authorized_by) and names_a_kept_person?(authorized_by, kept_names)

        signer_name = fake_name({:authorized_by, id}, false)

        team = %{
          id: id,
          kept?: kept?,
          name: name,
          subdomain: subdomain,
          mailing_address: address,
          authorized_by: authorized_by,
          place: place,
          province: province,
          fake_name: if(kept?, do: name, else: "#{place} #{suffix}"),
          fake_subdomain: if(kept?, do: subdomain, else: slug(place) <> "sar"),
          fake_mailing_address:
            if(kept? or is_nil(address),
              do: address,
              else: "PO Box #{1000 + hash({:box, id}, 8000)}\n#{place}, #{province}"
            ),
          fake_authorized_by:
            fake_authorized_by(
              id,
              authorized_by,
              kept? and names_a_kept_person?(authorized_by, kept_names)
            ),
          authorized_by_phone: blank_to_nil(signer_phone),
          authorized_by_email: blank_to_nil(signer_email),
          kept_signer?: kept_signer?,
          fake_authorized_by_phone:
            if(kept_signer? or is_nil(blank_to_nil(signer_phone)),
              do: signer_phone,
              else: fake_phone({:authorized_by, id}, signer_phone, province)
            ),
          fake_authorized_by_email:
            if(kept_signer? or is_nil(blank_to_nil(signer_email)),
              do: signer_email,
              else: email_from_name(signer_name)
            )
        }

        {team, MapSet.put(used, place)}
      end)

    teams
  end

  defp unused_place(key, used) do
    start = hash(key, length(@places))

    Enum.find_value(0..(length(@places) - 1), fn i ->
      place = Enum.at(@places, rem(start + i, length(@places)))
      if place not in used, do: place
    end) || raise "More teams than fake places. Add places to @places."
  end

  # A kept team still loses a signer who isn't kept.
  defp names_a_kept_person?(nil, _kept_names), do: true

  defp names_a_kept_person?(value, kept_names) do
    Enum.any?(kept_names, &(&1 && String.contains?(String.downcase(value), String.downcase(&1))))
  end

  defp fake_authorized_by(_id, nil, _kept?), do: nil
  defp fake_authorized_by(_id, value, true), do: value

  defp fake_authorized_by(id, value, false) do
    role = value |> String.split(",", parts: 2) |> Enum.at(1)
    name = fake_name({:authorized_by, id}, false)
    if role, do: "#{name},#{role |> String.split("\n") |> hd()}", else: name
  end

  defp fake_people(members, kept?, team_by_id) do
    for [id, team_id, name, email, phone, address] = row <- members do
      team = Map.fetch!(team_by_id, team_id)
      # One person on two teams shares an email, so key the fakes on it when there is one.
      key = if email && email != "", do: String.downcase(email), else: {:member, id}

      %{
        id: id,
        kept?: kept?.(row),
        name: name,
        email: blank_to_nil(email),
        phone: blank_to_nil(phone),
        address: blank_to_nil(address),
        fake_name: name && fake_name(key, String.contains?(name, ",")),
        fake_phone: blank_to_nil(phone) && fake_phone(key, phone, team.province),
        fake_address: blank_to_nil(address) && fake_address(key, team)
      }
    end
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)

  defp fake_name(key, last_first?) do
    first = pick(@first_names, {:first, key})
    last = pick(@last_names, {:last, key})
    if last_first?, do: "#{last}, #{first}", else: "#{first} #{last}"
  end

  defp fake_phone(key, phone, province) do
    area = Map.get(@area_codes, province, "604")
    line = hash({:phone, key}, 10_000) |> Integer.to_string() |> String.pad_leading(4, "0")
    digits = String.replace(phone, ~r/\D/, "")

    cond do
      String.contains?(phone, "-") -> "#{area}-555-#{line}"
      String.length(digits) == 11 -> "1#{area}555#{line}"
      true -> "#{area}555#{line}"
    end
  end

  defp fake_address(key, team) do
    number = 100 + hash({:house, key}, 9900)
    street = pick(@streets, {:street, key})
    kind = pick(@street_kinds, {:kind, key})
    "#{number} #{street} #{kind}, #{team.place}, #{team.province}"
  end

  # Real email → fake, for members and users alike, unique because users.email is.
  defp fake_emails(conn, people, admins) do
    member_emails =
      people
      |> Enum.filter(& &1.email)
      |> Enum.uniq_by(&String.downcase(&1.email))
      |> Enum.sort_by(&String.downcase(&1.email))
      |> Enum.map(fn p ->
        real = String.downcase(p.email)
        if p.kept?, do: {real, p.email}, else: {real, email_from_name(p.fake_name)}
      end)

    user_emails =
      for [email] <- rows(conn, "SELECT email FROM users"),
          real = String.downcase(email),
          not List.keymember?(member_emails, real, 0) do
        if real in admins, do: {real, email}, else: {real, fake_email_for(email)}
      end

    {map, _} =
      Enum.reduce(member_emails ++ user_emails, {%{}, MapSet.new()}, fn {real, fake},
                                                                        {map, used} ->
        fake =
          if real in admins or real == String.downcase(fake),
            do: fake,
            else: unique(fake, real, used)

        {Map.put(map, real, fake), MapSet.put(used, String.downcase(fake))}
      end)

    map
  end

  defp fake_email_for(email), do: email_from_name(fake_name(String.downcase(email), false))

  defp email_from_name(name) do
    local =
      name
      |> String.split(", ")
      |> Enum.reverse()
      |> Enum.join(".")
      |> String.replace(" ", ".")
      |> String.downcase()

    local <> "@example.com"
  end

  defp unique(fake, real, used) do
    if String.downcase(fake) in used do
      [local, domain] = String.split(fake, "@")
      unique("#{local}#{hash({:dup, real, fake}, 100)}@#{domain}", real, used)
    else
      fake
    end
  end

  defp sanitize_activities(conn, team_by_id, scrub) do
    # Only an incident's text fields are replaced; every other activity's are scrubbed.
    text_fields =
      rows(conn, "SELECT team_id, target, d4h_custom_field_id, field_type FROM custom_fields")
      |> Enum.filter(fn [_, target | _] -> target == "incident" end)
      |> Enum.group_by(fn [team_id, target | _] -> {team_id, target} end)
      |> Map.new(fn {key, fields} ->
        {key,
         MapSet.new(fields, fn [_, _, d4h_id, type] ->
           if type in ["text", "text_area"],
             do: {:text, to_string(d4h_id)},
             else: {:field, to_string(d4h_id)}
         end)}
      end)

    sql = """
    SELECT id, team_id, activity_kind, title, description, address, coordinate, tags,
      custom_values FROM activities
    """

    for [id, team_id, kind, title, description, address, coordinate, tags, custom_values] <-
          rows(conn, sql) do
      team = Map.fetch!(team_by_id, team_id)
      incident? = kind == "incident"

      title = if incident?, do: pick(@incident_titles, {:incident, id}), else: scrub.(title)
      description = blank_to_nil(description) && "Notes for this #{kind}."

      address =
        cond do
          is_nil(blank_to_nil(address)) -> address
          incident? -> "#{team.place}, #{team.province}"
          true -> scrub.(address)
        end

      coordinate =
        if incident?,
          do: jitter(coordinate, hash({:angle, id}, 360), 1 + hash({:km, id}, 1000) / 1000),
          else: coordinate

      exec(
        conn,
        "UPDATE activities SET title = ?, description = ?, address = ?, coordinate = ?, tags = ?, custom_values = ? WHERE id = ?",
        [
          title,
          description,
          address,
          coordinate,
          scrub.(tags),
          custom_values(
            custom_values,
            Map.get(text_fields, {team_id, kind}, MapSet.new()),
            scrub
          ),
          id
        ]
      )
    end
  end

  # An incident's typed notes say what happened to whom, so they go; a choice, a number,
  # or a date stays. A key with no field left can't be told apart, so it's scrubbed.
  defp custom_values(nil, _text_fields, _scrub), do: nil

  defp custom_values(json, text_fields, scrub) do
    json
    |> Jason.decode!()
    |> Map.new(fn {key, value} ->
      cond do
        MapSet.member?(text_fields, {:text, key}) and is_binary(value) ->
          {key, "Notes for this incident."}

        MapSet.member?(text_fields, {:field, key}) ->
          {key, value}

        true ->
          {key, scrub_json(value, scrub)}
      end
    end)
    |> Jason.encode!()
  end

  # Moves a point 1–2 km, so it no longer points at someone's home.
  defp jitter(nil, _degrees, _km), do: nil

  defp jitter(coordinate, degrees, km) do
    with [lat, lng] <- String.split(coordinate, ","),
         {lat, ""} <- Float.parse(String.trim(lat)),
         {lng, ""} <- Float.parse(String.trim(lng)),
         true <- lat != 0.0 or lng != 0.0 do
      angle = degrees * :math.pi() / 180
      lat = lat + km / 111 * :math.sin(angle)
      lng = lng + km / (111 * :math.cos(lat * :math.pi() / 180)) * :math.cos(angle)
      :io_lib.format("~.5f,~.5f", [lat, lng]) |> to_string()
    else
      _ -> coordinate
    end
  end

  # Emergency contacts are other people, so every member's are faked, kept members'
  # too. A fake comes from the real value, so a contact reads the same in `members` and
  # in a change set's old and new values.
  defp fake_contacts(conn, team_by_id, kept_names) do
    sql = """
    SELECT team_id, primary_emergency_contact, secondary_emergency_contact FROM members
    UNION ALL SELECT team_id, old_value, new_value FROM change_set_rows
    """

    pairs =
      for [team_id, a, b] <- rows(conn, sql),
          json <- [a, b],
          contact <- contacts_in(json),
          {real, fake} <- contact_pairs(contact, Map.fetch!(team_by_id, team_id).province),
          not MapSet.member?(kept_names, real),
          do: {real, fake}

    Enum.uniq_by(pairs, &elem(&1, 0))
  end

  defp contacts_in(nil), do: []

  # A member's column holds the contact itself; a change set's value nests it by key.
  defp contacts_in(json) do
    case Jason.decode(json) do
      {:ok, %{"name" => _} = contact} ->
        [contact]

      {:ok, %{} = map} ->
        for key <- ~w(primary_emergency_contact secondary_emergency_contact),
            %{} = contact <- [map[key]],
            do: contact

      _ ->
        []
    end
  end

  defp contact_pairs(contact, province) do
    fake = fake_contact(contact, province)

    for key <- ~w(name primary_phone secondary_phone),
        real = if(key == "name", do: identifying_name(contact[key]), else: contact[key]),
        is_binary(real),
        real != fake[key],
        do: {real, fake[key]}
  end

  defp fake_contact(contact, province) do
    Map.new(contact, fn
      {"name", name} when is_binary(name) ->
        {"name",
         blank_to_nil(name) &&
           fake_name({:contact, String.downcase(name)}, String.contains?(name, ","))}

      {key, phone} when key in ["primary_phone", "secondary_phone"] and is_binary(phone) ->
        digits = String.replace(phone, ~r/\D/, "")
        {key, blank_to_nil(phone) && fake_phone({:contact, digits}, phone, province)}

      other ->
        other
    end)
  end

  defp sanitize_contacts(conn, team_by_id, scrub) do
    province = fn team_id -> Map.fetch!(team_by_id, team_id).province end

    for [id, team_id, primary, secondary] <-
          rows(
            conn,
            "SELECT id, team_id, primary_emergency_contact, secondary_emergency_contact FROM members"
          ) do
      exec(
        conn,
        "UPDATE members SET primary_emergency_contact = ?, secondary_emergency_contact = ? WHERE id = ?",
        [
          contact_json(primary, province.(team_id)),
          contact_json(secondary, province.(team_id)),
          id
        ]
      )
    end

    for [id, team_id, old_value, new_value] <-
          rows(conn, "SELECT id, team_id, old_value, new_value FROM change_set_rows") do
      exec(conn, "UPDATE change_set_rows SET old_value = ?, new_value = ? WHERE id = ?", [
        change_json(old_value, province.(team_id), scrub),
        change_json(new_value, province.(team_id), scrub),
        id
      ])
    end
  end

  defp contact_json(nil, _province), do: nil

  defp contact_json(json, province),
    do: json |> Jason.decode!() |> fake_contact(province) |> Jason.encode!()

  defp change_json(nil, _province, _scrub), do: nil

  defp change_json(json, province, scrub) do
    case Jason.decode(json) do
      {:ok, %{} = map} ->
        map
        |> Map.new(fn
          {key, %{} = contact}
          when key in ["primary_emergency_contact", "secondary_emergency_contact"] ->
            {key, fake_contact(contact, province)}

          {key, value} ->
            {key, scrub_json(value, scrub)}
        end)
        |> Jason.encode!()

      {:ok, value} ->
        value |> scrub_json(scrub) |> Jason.encode!()

      {:error, _} ->
        scrub.(json)
    end
  end

  # A home reads as its member's address, and its point moves 1–2 km in a direction and
  # distance drawn fresh each run, so the copy can't be undone back to the real house.
  defp sanitize_homes(conn, people) do
    by_id = Map.new(people, &{&1.id, &1})

    for [id, member_id, coordinate] <-
          rows(conn, "SELECT id, member_id, coordinate FROM home_coordinates"),
        p = Map.fetch!(by_id, member_id),
        not p.kept? do
      exec(conn, "UPDATE home_coordinates SET address = ?, coordinate = ? WHERE id = ?", [
        p.fake_address,
        jitter(coordinate, :rand.uniform() * 360, 1 + :rand.uniform()),
        id
      ])
    end
  end

  # A saved PDF holds the real text and logos, and the scan can't read it, so each one
  # becomes the same placeholder. Its row stays, so a download or an email still works.
  defp sanitize_published_pdfs(conn, scrub) do
    {:ok, placeholder} =
      Service.Typst.compile("""
      #set page(paper: "us-letter")
      Sanitized copy: this PDF was removed.
      """)

    sha256 = :sha256 |> :crypto.hash(placeholder) |> Base.encode16(case: :lower)
    exec(conn, "UPDATE published_pdf_files SET bytes = ?", [{:blob, placeholder}])

    sql = """
    SELECT id, title, subject, signed_by, signed_for, keep, answers, shows FROM published_pdfs
    """

    for [id, title, subject, signed_by, signed_for, keep, answers, shows] <- rows(conn, sql) do
      title = scrub.(title)

      exec(
        conn,
        """
        UPDATE published_pdfs SET code = ?, title = ?, filename = ?, subject = ?, signed_by = ?,
          signed_for = ?, keep = ?, answers = ?, shows = ?, byte_size = ?, sha256 = ? WHERE id = ?
        """,
        [
          App.Model.PublishedPDF.generate_code(),
          title,
          Service.StringHelpers.to_filename(title <> ".pdf"),
          scrub.(subject),
          scrub.(signed_by),
          scrub.(signed_for),
          scrub_json_text(keep, scrub),
          scrub_json_text(answers, scrub),
          scrub_json_text(shows, scrub),
          byte_size(placeholder),
          sha256,
          id
        ]
      )
    end
  end

  # Every text column the scan reads gets the scrub too, so a column added later is
  # covered without a line here. JSON is scrubbed string by string.
  defp scrub_columns(conn, scrub) do
    for table <- tables(conn), column <- text_columns(conn, table) do
      sql = ~s(SELECT rowid, "#{column}" FROM "#{table}" WHERE "#{column}" IS NOT NULL)

      for [id, value] <- rows(conn, sql), is_binary(value) do
        scrubbed =
          if String.starts_with?(value, ["{", "["]),
            do: scrub_json_text(value, scrub),
            else: scrub.(value)

        if scrubbed != value,
          do:
            exec(conn, ~s(UPDATE "#{table}" SET "#{column}" = ? WHERE rowid = ?), [scrubbed, id])
      end
    end
  end

  # JSON is scrubbed string by string, since a scrub of the raw text misses escaped
  # characters and can break the JSON.
  defp scrub_json_text(json, scrub) do
    case Jason.decode(json) do
      {:ok, value} -> value |> scrub_json(scrub) |> Jason.encode!()
      {:error, _} -> scrub.(json)
    end
  end

  defp scrub_json(value, scrub) when is_binary(value), do: scrub.(value)
  defp scrub_json(value, scrub) when is_list(value), do: Enum.map(value, &scrub_json(&1, scrub))

  defp scrub_json(%{} = value, scrub),
    do: Map.new(value, fn {k, v} -> {k, scrub_json(v, scrub)} end)

  defp scrub_json(value, _scrub), do: value

  # ---- Replacing and finding real values in free text

  defp replacements(people, teams, emails, contacts) do
    people_pairs =
      for p <- people,
          not p.kept?,
          {real, fake} <- [
            {identifying_name(p.name), p.fake_name},
            {p.address, p.fake_address},
            {p.phone, p.fake_phone}
          ],
          do: {real, fake}

    subdomains = MapSet.new(teams, &String.downcase(&1.subdomain))

    team_pairs =
      for t <- teams,
          not t.kept?,
          {real, fake} <-
            [{t.name, t.fake_name}, {t.subdomain, abbreviation(t, subdomains)}] ++
              mailing_pairs(t),
          do: {real, fake}

    signer_pairs =
      for t <- teams,
          not t.kept_signer?,
          {real, fake} <- [
            {t.authorized_by_phone, t.fake_authorized_by_phone},
            {t.authorized_by_email, t.fake_authorized_by_email}
          ],
          do: {real, fake}

    # Later pairs win a clash, so a member's own fakes beat a contact's or a signer's.
    pairs = contacts ++ signer_pairs ++ Enum.to_list(emails) ++ people_pairs ++ team_pairs

    # A value a kept member or team also has stays, or the scrub would rewrite their rows.
    kept =
      MapSet.new(
        Enum.flat_map(Enum.filter(people, & &1.kept?), &[&1.name, &1.email, &1.phone, &1.address]) ++
          Enum.flat_map(Enum.filter(teams, & &1.kept?), fn t ->
            [t.name, t.subdomain, t.authorized_by | mailing_lines(t.mailing_address)]
          end),
        &(&1 && String.downcase(&1, :ascii))
      )

    map =
      for {real, fake} <- pairs,
          real,
          String.length(real) >= 4,
          real != fake,
          key = String.downcase(real, :ascii),
          not MapSet.member?(kept, key),
          into: %{},
          do: {key, fake}

    {compile(Map.keys(map)), map}
  end

  # A team's initials, unless they're another team's real subdomain.
  defp abbreviation(t, subdomains) do
    initials = initials(t.place) <> "SAR"
    if String.downcase(initials) in subdomains, do: t.fake_subdomain, else: initials
  end

  # A hall's street line, such as an exercise's address at the hall, reads as the fake
  # box; the town line as the fake town.
  defp mailing_pairs(%{mailing_address: nil}), do: []

  defp mailing_pairs(t) do
    [box, town] = String.split(t.fake_mailing_address, "\n")

    for line <- mailing_lines(t.mailing_address),
        do: {line, if(line =~ ~r/^\d/, do: box, else: town)}
  end

  # A line that's only the country names no one.
  defp mailing_lines(nil), do: []

  defp mailing_lines(address) do
    for line <- String.split(address, "\n"),
        line = String.trim(line),
        line != "",
        String.downcase(line) != "canada",
        do: line
  end

  # A one-word name, such as "Andrew", or the app's own name on a bot member, says who
  # nobody is, and replacing it everywhere breaks kept text such as a signer's email.
  defp identifying_name(nil), do: nil

  defp identifying_name(name) do
    words = String.split(name, ~r/[\s,]+/, trim: true)
    if length(words) >= 2 and String.downcase(name) != "sar duty", do: name
  end

  defp scrub(nil, _replacements), do: nil
  defp scrub(text, {nil, _map}), do: text

  defp scrub(text, {pattern, map}) do
    # :ascii keeps byte offsets the same, so matches in the lowercase copy splice the original.
    lower = String.downcase(text, :ascii)

    {parts, last} =
      Enum.reduce(:binary.matches(lower, pattern), {[], 0}, fn {at, len}, {parts, from} ->
        fake = Map.fetch!(map, binary_part(lower, at, len))
        {[fake, binary_part(text, from, at - from) | parts], at + len}
      end)

    IO.iodata_to_binary(Enum.reverse([binary_part(text, last, byte_size(text) - last) | parts]))
  end

  defp compile([]), do: nil
  defp compile(needles), do: :binary.compile_pattern(needles)

  defp check_for_leaks(conn, people, teams, emails, contacts) do
    fakes =
      MapSet.new(
        Enum.flat_map(people, &[&1.fake_name, &1.fake_address, &1.fake_phone]) ++
          Enum.flat_map(teams, &[&1.fake_name, &1.fake_subdomain, &1.fake_mailing_address]) ++
          Enum.flat_map(teams, &[&1.fake_authorized_by_phone, &1.fake_authorized_by_email]) ++
          Enum.map(contacts, &elem(&1, 1)) ++
          Map.values(emails),
        &(&1 && String.downcase(&1, :ascii))
      )

    kept =
      MapSet.new(
        Enum.flat_map(Enum.filter(people, & &1.kept?), &[&1.name, &1.email, &1.phone, &1.address]) ++
          Enum.flat_map(
            Enum.filter(teams, & &1.kept?),
            &[&1.name, &1.mailing_address, &1.authorized_by]
          ),
        &(&1 && String.downcase(&1, :ascii))
      )

    needles =
      (Enum.flat_map(
         Enum.reject(people, & &1.kept?),
         &[identifying_name(&1.name), &1.email, &1.phone, &1.address]
       ) ++
         Enum.flat_map(Enum.reject(teams, & &1.kept?), fn t ->
           [t.name, t.subdomain, t.authorized_by | mailing_lines(t.mailing_address)]
         end) ++
         Enum.flat_map(
           Enum.reject(teams, & &1.kept_signer?),
           &[&1.authorized_by_phone, &1.authorized_by_email]
         ) ++
         Enum.map(contacts, &elem(&1, 0)))
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&(&1 |> String.trim() |> String.downcase(:ascii)))
      |> Enum.filter(&(String.length(&1) >= 5))
      |> Enum.reject(&(MapSet.member?(fakes, &1) or MapSet.member?(kept, &1)))
      |> Enum.uniq()

    pattern = compile(needles)

    leaks =
      for table <- tables(conn),
          col <- text_columns(conn, table),
          [id, value] <-
            rows(conn, ~s(SELECT rowid, "#{col}" FROM "#{table}" WHERE "#{col}" IS NOT NULL)),
          is_binary(value),
          pattern,
          match = :binary.match(String.downcase(value, :ascii), pattern),
          match != :nomatch do
        {at, len} = match
        "#{table}.#{col} row #{id}: #{binary_part(String.downcase(value, :ascii), at, len)}"
      end

    if leaks != [] do
      exec(conn, "ROLLBACK")

      leaks
      |> Enum.frequencies_by(&String.replace(&1, ~r/ row \d+/, ""))
      |> Enum.each(fn {leak, n} -> IO.puts("#{n}× #{leak}") end)

      raise "#{length(leaks)} real values are still in the copy. Nothing was written."
    end

    IO.puts("Checked #{length(needles)} real values across every text column: none left.")
  end

  defp tables(conn) do
    rows(conn, "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
    |> Enum.map(&hd/1)
    |> Enum.reject(&(&1 == "schema_migrations"))
  end

  defp text_columns(conn, table) do
    for [_, name, type | _] <- rows(conn, "PRAGMA table_info(\"#{table}\")"),
        String.upcase(type) in ["TEXT", "JSON", ""],
        do: name
  end

  # ---- Helpers

  defp province(nil), do: "BC"

  defp province(address) do
    case Regex.run(~r/\b(BC|AB|SK|MB|ON|QC|NB|NS|PE|NL|YT|NT|NU)\b/, address) do
      [_, province] -> province
      _ -> "BC"
    end
  end

  defp pick(list, key), do: Enum.at(list, hash(key, length(list)))
  defp hash(key, range), do: :erlang.phash2(key, range)
  defp slug(place), do: place |> String.downcase() |> String.replace(~r/[^a-z]/, "")
  defp initials(place), do: place |> String.split() |> Enum.map_join(&String.first/1)

  defp rows(conn, sql, args \\ []) do
    {:ok, statement} = Exqlite.Sqlite3.prepare(conn, sql)
    :ok = Exqlite.Sqlite3.bind(statement, args)
    {:ok, rows} = Exqlite.Sqlite3.fetch_all(conn, statement)
    :ok = Exqlite.Sqlite3.release(conn, statement)
    rows
  end

  defp exec(conn, sql, args \\ []), do: rows(conn, sql, args)
end

Sanitize.run(System.argv())
