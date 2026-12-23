defmodule App.Report.Catalog do
  @moduledoc """
  The subjects and fields a report can read (#768): an allowlist. Never emergency
  contacts, letter text, or keys. A member's email, mobile number, and address are team
  admins' fields, as their page shows them (#827); an activity's address and place are
  for everyone who reads activities, as its page shows them.

  A field is a rule's existing home, never a copy: `status` is
  `Attendance.status_word_dynamic/1`, `standing` is `Standing.dynamic/1`, `counted` is
  `Member.counted_dynamic/0`, and `not_seen(days)` is `Member.not_seen_query/4`. A field
  with a `query` is that rule's own query of ids (#784), such as `recent`, which is
  `Activity.finished_recently/3`. `milestones` is `Milestone.query/3`'s SQL (#1187), and
  a check's `problem_count` is `Check.answer_counts_query/1`'s (#1241).
  `tax_credit_hours` is `CountTaxCreditHours.by_year/3`,
  the hours the letters print (#918). Each subject's `source` scopes its rows to the team
  before a query's `where` runs.
  """

  import Ecto.Query

  alias App.Model.Activity
  alias App.Model.Attendance
  alias App.Model.Check
  alias App.Model.CheckAnswer
  alias App.Model.EquipmentItem
  alias App.Model.EquipmentProblem
  alias App.Model.EquipmentUsage
  alias App.Model.Group
  alias App.Model.GroupMember
  alias App.Model.Member
  alias App.Model.MemberCard
  alias App.Model.MemberPhoto
  alias App.Model.MemberQualificationAward
  alias App.Model.Milestone
  alias App.Model.Organization
  alias App.Model.Qualification
  alias App.Model.Standing
  alias App.Model.Tag
  alias App.Model.Team
  alias App.Model.Trip
  alias App.Operation.CountTaxCreditHours
  alias App.Report.Context
  alias App.Report.CustomFields
  alias App.Report.Field
  alias App.Report.LocalTime
  alias App.Report.Source
  alias App.Report.SQL
  alias App.Report.Subject
  alias App.ViewModel.EquipmentItemFormViewModel

  @subjects ~w(activities attendance members awards qualifications equipment equipment_use checks
               check_lines problems groups milestones tax_credit_hours team organization)

  @doc "The subjects' names, in the order the editor lists them."
  def names, do: @subjects

  @doc "Every subject."
  def subjects, do: Enum.map(@subjects, &subject/1)

  @doc "The subject named `name`, or nil."
  def subject("activities") do
    %Subject{
      name: "activities",
      label: "Activities",
      one: "activity",
      many: "activities",
      source: &activities/1,
      fields: activity_fields()
    }
  end

  def subject("attendance") do
    %Subject{
      name: "attendance",
      label: "Attendance",
      one: "row",
      many: "rows",
      source: &attendance/1,
      parents: %{"member" => {"members", :member_id}, "activity" => {"activities", :activity_id}},
      fields: [
        id(),
        parent("member", "Member", :member),
        parent("activity", "Activity", :activity),
        %Field{
          name: "status",
          label: "Status",
          type: :choice,
          column: :status,
          about: "Attended, Signed up, Absent, Can't make it, or No reply.",
          choices: fn _ -> statuses() end
        },
        date(:started_at, "Started"),
        date(:finished_at, "Finished"),
        %Field{
          name: "hours",
          label: "Hours",
          type: :hours,
          column: :hours,
          about:
            "From the row's start to its finish, or the duration the team's records give when it lacks either."
        },
        %Field{
          name: "km",
          label: "Distance",
          type: :km,
          column: :km,
          about: "The round trip Travel counts for the row. Empty when not set."
        },
        date(:replied_at, "Replied")
      ]
    }
  end

  def subject("members") do
    %Subject{
      name: "members",
      label: "Members",
      one: "member",
      many: "members",
      source: &members/1,
      fields:
        member_fields() ++
          member_rule_fields() ++ member_list_fields() ++ id_card_fields() ++ photo_fields()
    }
  end

  def subject("awards") do
    %Subject{
      name: "awards",
      label: "Awards",
      one: "award",
      many: "awards",
      source: &awards/1,
      parents: %{
        "member" => {"members", :member_id},
        "qualification" => {"qualifications", :qualification_id}
      },
      fields: [
        id(),
        parent("member", "Member", :member),
        parent("qualification", "Qualification", :qualification),
        date(:starts_at, "Starts"),
        date(:ends_at, "Expires"),
        bool(:current, "Current", "Whether it has started and not ended.")
      ]
    }
  end

  def subject("qualifications") do
    %Subject{
      name: "qualifications",
      label: "Qualifications",
      one: "qualification",
      many: "qualifications",
      source: &qualifications/1,
      fields: [
        id(),
        record("title", "Qualification", :qualification, :title),
        number(
          :expires_months,
          "Lasts",
          "How many months an award lasts, or null when it never expires."
        )
      ]
    }
  end

  def subject("equipment") do
    %Subject{
      name: "equipment",
      label: "Equipment",
      one: "item",
      many: "items",
      source: &equipment/1,
      parents: %{"holder" => {"members", :member_id}},
      fields: [
        id(),
        record("title", "Item", :item, :title),
        %Field{
          name: "type",
          label: "Type",
          type: :choice,
          column: :type,
          choices: fn _ -> EquipmentItemFormViewModel.types() end
        },
        %Field{
          name: "kind",
          label: "Kind",
          type: :text,
          column: :kind,
          choices: &equipment_kinds/1
        },
        %Field{
          name: "status",
          label: "Status",
          type: :choice,
          column: :status,
          choices: fn _ -> EquipmentItem.statuses() end
        },
        text(:barcode, "Barcode"),
        text(:serial, "Serial"),
        text(:brand, "Brand"),
        text(:model, "Model"),
        text(:location, "Location"),
        date(:expires_at, "Expires"),
        parent("holder", "Held by", :member),
        money(:cost_per_km, "Cost per km", "What it costs per km, or its kind's cost."),
        money(:cost_per_hour, "Cost per hour", "What it costs per hour, or its kind's cost."),
        money(:cost_per_use, "Cost per use", "What it costs per use, or its kind's cost.")
      ]
    }
  end

  def subject("equipment_use") do
    %Subject{
      name: "equipment_use",
      label: "Equipment use",
      one: "use",
      many: "uses",
      source: &equipment_use/1,
      parents: %{
        "activity" => {"activities", :activity_id},
        "item" => {"equipment", :equipment_item_id}
      },
      fields: [
        id(),
        parent("activity", "Activity", :activity),
        parent("item", "Item", :item),
        %Field{name: "hours", label: "Hours", type: :hours, column: :hours},
        %Field{name: "km", label: "Distance", type: :km, column: :km},
        number(:quantity, "Used", "How many of a supply were used.")
      ]
    }
  end

  def subject("checks") do
    %Subject{
      name: "checks",
      label: "Checks",
      one: "check",
      many: "checks",
      counts_rows?: true,
      source: &checks/1,
      parents: check_parents(),
      fields: [
        id(),
        %{
          date(:checked_at, "Date")
          | about: "When it was saved. It opens the check.",
            cell: :check
        },
        parent("item", "Item", :item),
        text(:checklist, "Checklist", "The checklist's name when the check was saved."),
        parent("member", "Member", :member),
        number(:problem_count, "Problems", "How many lines were answered Problem or Missing."),
        number(:skipped_count, "Skipped", "How many lines were answered Skipped."),
        text(
          :readings,
          "Readings",
          "The readings written down: Odometer (km) 84,212; Engine hours 1,204."
        )
      ]
    }
  end

  def subject("check_lines") do
    %Subject{
      name: "check_lines",
      label: "Check lines",
      one: "line",
      many: "lines",
      counts_rows?: true,
      source: &check_lines/1,
      parents: check_parents(),
      fields: [
        id(),
        %{date(:checked_at, "Date") | about: "When its check was saved."},
        parent("item", "Item", :item),
        text(:checklist, "Checklist", "The checklist's name when the check was saved."),
        parent("member", "Member", :member),
        text(:line, "Line", "The line's text when the check was saved."),
        %Field{
          name: "answer",
          label: "Answer",
          type: :choice,
          column: :answer,
          choices: fn _ -> check_answers() end
        },
        text(:note, "Note")
      ]
    }
  end

  def subject("problems") do
    %Subject{
      name: "problems",
      label: "Problems",
      one: "problem",
      many: "problems",
      counts_rows?: true,
      source: &problems/1,
      parents: check_parents(),
      fields: [
        id(),
        %{
          date(:opened_at, "Opened")
          | about: "When the check that found it was saved. It opens that check.",
            cell: :check
        },
        parent("item", "Item", :item),
        text(:line, "Problem", "The line it was found on."),
        text(:note, "Note", "What's wrong."),
        text(:checklist, "Checklist", "The checklist of the check that found it."),
        %{parent("member", "Member", :member) | about: "Who did the check that found it."},
        %{date(:closed_at, "Closed") | about: "When it closed. Empty while it's open."},
        %Field{
          name: "closed_as",
          label: "Closed as",
          type: :choice,
          column: :closed_as,
          about: "Fixed, or Retired when its item was. Empty while it's open.",
          choices: fn _ -> [{"Fixed", "fixed"}, {"Retired", "retired"}] end
        },
        %Field{
          name: "days_open",
          label: "Days open",
          type: :number,
          about: "Whole days from Opened to Closed, or to today while it's open.",
          sql: &days_open_sql/3
        }
      ]
    }
  end

  def subject("groups") do
    %Subject{
      name: "groups",
      label: "Groups",
      one: "group",
      many: "groups",
      source: &groups/1,
      fields: [
        id(),
        record("title", "Group", :group, :title),
        number(:member_count, "Members", "How many current members are in it.")
      ]
    }
  end

  def subject("milestones") do
    %Subject{
      name: "milestones",
      label: "Milestones",
      one: "milestone",
      many: "milestones",
      source: &milestones/1,
      parents: %{"member" => {"members", :member_id}, "activity" => {"activities", :activity_id}},
      fields: [
        id(),
        parent("member", "Member", :member),
        %Field{
          name: "kind",
          label: "Kind",
          type: :choice,
          column: :kind,
          about: "Hours, Years, or Incidents.",
          choices: fn _ -> milestone_kinds() end
        },
        number(:count, "Count", "The line reached: 2000 for 2,000 hours, 10 for 10 years."),
        text(:milestone, "Milestone", "What was reached, as the Milestones page says it."),
        date(:reached, "Reached"),
        %{
          parent("activity", "Activity", :activity)
          | about: "The activity that reached it. Empty for years."
        },
        %Field{
          name: "reached_in",
          label: "Reached in",
          type: :bool,
          args: [:period],
          sql: &reached_in_sql/3,
          about: "reached_in('90d'): reached in the period, as Milestones' Period."
        }
      ]
    }
  end

  def subject("tax_credit_hours") do
    %Subject{
      name: "tax_credit_hours",
      label: "Tax credit hours",
      one: "row",
      many: "rows",
      source: &tax_credit_hours/1,
      parents: %{"member" => {"members", :member_id}},
      fields: [
        id(),
        parent("member", "Member", :member),
        number(:year, "Year", "The year the hours count in, as a letter for that year."),
        hours(:primary, "Primary", "Primary hours, as a letter prints them."),
        hours(:secondary, "Secondary", "Secondary hours, as a letter prints them."),
        hours(:total, "Total", "Primary and secondary hours together.")
      ]
    }
  end

  def subject("team") do
    %Subject{
      name: "team",
      label: "Team",
      one: "team",
      many: "teams",
      source: &team/1,
      fields: [
        id(),
        text(:name, "Team", "The team's name."),
        text(:legal_name, "Legal name", "The name tax credit letters print."),
        %{text(:mailing_address, "Mailing address") | cell: :address},
        text(:city, "City", "The city a form prints after the mailing address."),
        text(:postal_code, "Postal code", "The postal code a form prints after the city."),
        text(:signer, "Signer", "Who signs tax credit letters."),
        text(:signer_title, "Signer's title"),
        %{text(:signer_phone, "Signer's phone") | cell: :phone},
        %{text(:signer_email, "Signer's email") | cell: :email}
      ]
    }
  end

  def subject("organization") do
    %Subject{
      name: "organization",
      label: "Organization",
      one: "organization",
      many: "organizations",
      source: &organization/1,
      fields: [
        id(),
        text(:name, "Organization", "The organization's name."),
        text(:short_name, "Short name"),
        %{text(:website, "Website") | cell: :link}
      ]
    }
  end

  def subject(_name), do: nil

  defp check_parents,
    do: %{"item" => {"equipment", :equipment_item_id}, "member" => {"members", :member_id}}

  defp activity_fields do
    [
      id(),
      record("title", "Activity", :activity, :title),
      text(:ref_id, "ID", "The activity's ID."),
      %Field{
        name: "kind",
        label: "Kind",
        type: :choice,
        column: :kind,
        choices: fn _ -> activity_kinds() end,
        cell: :activity_kind
      },
      date(:started_at, "Started"),
      date(:finished_at, "Finished"),
      bool(
        :finished,
        "Has finished",
        "Whether it has finished: its finish is past. A form can wait for it."
      ),
      bool(:published, "Published"),
      list(:tags, "Tags", &tag_titles/1),
      number(
        :hours_tag_count,
        "Hours tags",
        "How many of the hours tags it has: 0, 1, or more."
      ),
      bool(
        :attendance_sent,
        "Attendance sent",
        "Whether a team admin sent its attendance from SAR Duty."
      ),
      number(:attended_count, "Attended", "How many members attended."),
      number(
        :signed_up_count,
        "Signed up",
        "How many members replied I'll be there, as its Enough at and Full at badges count."
      ),
      number(:enough_at, "Enough at", "How many people it needs. Empty when not set."),
      number(:full_at, "Full at", "How many people fill it. Empty when not set."),
      %Field{name: "attended_hours", label: "Hours", type: :hours, column: :attended_hours}
    ] ++ activity_place_fields() ++ activity_rule_fields()
  end

  # Where an activity is, as its page shows everyone who reads it (#827).
  defp activity_place_fields do
    [
      %{text(:address, "Address", "Where it is.") | cell: :address},
      %Field{
        name: "place",
        label: "Place",
        type: :place,
        column: :place,
        about: "Its latitude and longitude. Compare it only with is null or is not null."
      }
    ]
  end

  # What Activities searches, sorts, and filters by (#784).
  defp activity_rule_fields do
    [
      text(:tracking_number, "Tracking number"),
      # D4H's editor writes HTML; a report or a form reads its text (#970).
      %{text(:description, "Description") | cell: :html},
      %Field{
        name: "duration",
        label: "Duration",
        type: :hours,
        column: :duration,
        about: "How long it ran: a chore activity's, its members' chores."
      },
      bool(:chore, "Chore", "One of the team's chore activities."),
      rule(
        "recent",
        "Recent",
        "Started in the last 30 days and finished, as Activities' Last 30 days.",
        &recent/2
      ),
      rule(
        "missing_required_fields",
        "Missing fields",
        "A required field of its kind is empty.",
        &missing_fields/2
      )
    ]
  end

  defp member_fields do
    [
      id(),
      record("name", "Member", :member, :name),
      text(:ref_id, "ID", "The member's ID on the team."),
      text(:position, "Position"),
      date(:joined_at, "Joined"),
      %Field{
        name: "standing",
        label: "Standing",
        type: :choice,
        column: :standing,
        about: "Active, Away, Retiring, Not a person, or Retired.",
        choices: &standings/1,
        hidden_choices: &hidden_standings/1
      },
      bool(:counted, "Counted", "Whether SAR Duty counts them: not retiring, and a person."),
      bool(:person, "Person", "Whether they are a person, not a pager or a shared login."),
      list(:groups, "Groups", &group_titles/1),
      list(:qualifications, "Qualifications", &qualification_titles/1),
      date(:last_attended, "Last attended"),
      date(:left_at, "Left"),
      bool(:current, "Not retired", "On the team now: every member but the retired.")
    ] ++ on_team_fields()
  end

  defp on_team_fields,
    do: [
      on_team_field("years_on_team", "Years on the team", "years", 12),
      on_team_field("months_on_team", "Months on the team", "months", 1)
    ]

  defp on_team_field(name, label, unit, months) do
    %Field{
      name: name,
      label: label,
      type: :number,
      about:
        "Whole #{unit} from Joined to Left, or to today if not retired. Time away counts, " <>
          "unlike Milestones. A member who rejoined counts from when they first joined.",
      sql: fn table, [], context -> on_team_sql(table, months, context) end
    }
  end

  # Rules over a time frame: Needs attention's not_seen, and Members' Period (#784).
  defp member_rule_fields do
    [
      %Field{
        name: "not_seen",
        label: "Not seen",
        type: :bool,
        args: [:days],
        query: &not_seen/2,
        shown: &team_admin?/1,
        about:
          "not_seen(365): current members whose attendance clock is older than 365 days, as Needs attention counts."
      },
      %Field{
        name: "on_team",
        label: "On the team",
        type: :bool,
        args: [:period],
        query: &on_team/2,
        about: "on_team('2026'): on the team at any point in the period, as Members' Period."
      },
      %Field{
        name: "in_group",
        label: "In group",
        type: :bool,
        args: [:group],
        query: &in_group/2,
        about: "in_group('Callout'): in the group, as Members' Group filter."
      }
    ]
  end

  # What Members shows and filters by (#784).
  defp member_list_fields do
    [
      %Field{
        name: "activity_count",
        label: "Activities",
        type: :number,
        args: [:period, :tag],
        sql: &totals_sql(&1, &2, &3, :activity_count),
        about: "activity_count('2026', 'all'): activities attended in the period, with the tag."
      },
      %Field{
        name: "attended_minutes",
        label: "Hours",
        type: :hours,
        args: [:period, :tag],
        sql: &totals_sql(&1, &2, &3, :total_minutes),
        about: "attended_minutes('2026', 'all'): hours attended in the period, with the tag."
      }
    ] ++ for(field <- team_admin_fields(), do: %{field | shown: &team_admin?/1})
  end

  # The member's live card, as their ID Card tab shows it: blank with none. For printing
  # cards and loading codes into other apps.
  defp id_card_fields do
    for field <- [
          text(:id_card, "ID card", "The code printed on their ID card, as K7Q4M-2XA9H."),
          %{
            text(:id_card_link, "ID card link", "The page their ID card's QR code opens.")
            | cell: :link
          },
          %{date(:id_card_issued, "ID card issued") | about: "When their ID card was issued."}
        ],
        do: %{field | shown: &id_cards?/1}
  end

  defp id_cards?(%Context{team: team} = context),
    do: team.id_cards_enabled and team_admin?(context)

  defp photo_fields do
    [
      %Field{
        name: "photo",
        label: "Photo",
        type: :photo,
        column: :photo,
        about:
          "Their ID card photo, a link to their ID card tab, or an empty face with none. A photo waiting for a team admin is none.",
        shown: &photos?/1
      },
      %{
        bool(
          :has_photo,
          "Has photo",
          "Whether the team's records had a photo of them at the last check. An ID card needs one."
        )
        | shown: &photos?/1
      },
      %{
        rule(
          "photo_waiting",
          "Photo waiting",
          "Added a photo that waits for a team admin to check.",
          &photo_waiting/2
        )
        | shown: &member_photos?/1
      }
    ]
  end

  defp photos?(%Context{team: team} = context),
    do: (team.id_cards_enabled or team.member_photos_enabled) and team_admin?(context)

  defp member_photos?(%Context{team: team} = context),
    do: team.member_photos_enabled and team_admin?(context)

  # Team admins' own records, which a member's Members has never filtered by (#440), and
  # contact details, which members never see of each other (#827).
  defp team_admin_fields do
    [
      %{text(:email, "Email", "The email they log in with.") | cell: :email},
      %Field{name: "mobile", label: "Mobile number", type: :text, column: :mobile, cell: :phone},
      %{text(:address, "Address", "Their mailing address.") | cell: :address},
      rule(
        "details_missing",
        "Details missing",
        "A current member with no phone, working email, or address on file.",
        &details_missing/2
      ),
      %Field{
        name: "missing_details",
        label: "Missing",
        type: :text,
        about:
          "Which of mobile phone, working email, and address a member has none of, and why " <>
            "an email does not work.",
        sql: fn table, [], _context -> {Member.missing_details_sql(table), []} end
      },
      rule("holds_items", "Holds items", "Holds any of the team's items.", &holds_items/2)
    ] ++ login_fields()
  end

  defp login_fields do
    [
      rule(
        "can_log_in",
        "Can log in",
        "Can log in to the team's records.",
        &access(&1, &2, true)
      ),
      rule("no_access", "No access", "Has No access: cannot log in.", &access(&1, &2, false)),
      # Only for Members who share an email. Coast Range SAR, which every listed field
      # needs a value on, has no such pair: sharing would end both logins.
      %{
        rule(
          "shares_email",
          "Shares an email",
          "Has the same email as another member, so neither can log in as a member.",
          &shares_email/2
        )
        | hidden: true
      }
    ]
  end

  defp team_admin?(%Context{team_admin?: team_admin?}), do: team_admin?

  @doc """
  The field named `name` in `subject` that `context`'s team may read, or nil. A name in
  backticks is one of the team's D4H custom fields, by its title.
  """
  def field(%Subject{} = subject, "`" <> _ = name, %Context{} = context) do
    field = CustomFields.find(context, subject.name, name)
    if field && readable?(field, context), do: field
  end

  def field(%Subject{fields: fields}, name, %Context{} = context),
    do: Enum.find(fields, &(&1.name == name and readable?(&1, context)))

  @doc """
  The fields the editor lists for `subject`: all but the id, and those the team may read,
  then the team's custom fields.
  """
  def shown_fields(%Subject{} = subject, %Context{} = context),
    do:
      Enum.filter(
        subject.fields ++ custom_fields(subject, context),
        &(not &1.hidden and readable?(&1, context))
      )

  @doc "The team's custom fields in `subject`, readable or not."
  def custom_fields(%Subject{name: name}, %Context{} = context),
    do: CustomFields.fields(context, name)

  defp readable?(%Field{shown: nil}, _context), do: true
  defp readable?(%Field{shown: shown}, context), do: shown.(context)

  @doc """
  Whether `expr`, read in `subject`, names a field `context`'s team or viewer may not
  read, or compares a choice with a value they may not see, as `standing = 'away'` for a
  member, so a page's option, sort, or search with it drops out (#784). A name that isn't
  a field at all is the compiler's to report.
  """
  def reads_hidden?(%Subject{} = subject, expr, %Context{} = context),
    do:
      expr |> field_paths() |> Enum.any?(&hidden_path?(subject, &1, context)) or
        hidden_value?(subject, expr, context)

  defp hidden_value?(subject, {:op, _op, {:field, path, [], _}, {:literal, text, _}, _}, context)
       when is_binary(text),
       do: hidden_choice?(subject, path, text, context)

  defp hidden_value?(subject, {:op, _op, {:literal, text, _}, {:field, path, [], _}, _}, context)
       when is_binary(text),
       do: hidden_choice?(subject, path, text, context)

  defp hidden_value?(subject, {:in, {:field, path, [], _}, items, _negated?, _}, context),
    do:
      Enum.any?(items, fn
        {:literal, text, _} when is_binary(text) -> hidden_choice?(subject, path, text, context)
        _item -> false
      end)

  defp hidden_value?(subject, tuple, context) when is_tuple(tuple),
    do: hidden_value?(subject, Tuple.to_list(tuple), context)

  defp hidden_value?(subject, list, context) when is_list(list),
    do: Enum.any?(list, &hidden_value?(subject, &1, context))

  defp hidden_value?(_subject, _other, _context), do: false

  # A value or its label, as a query may compare with either.
  defp hidden_choice?(subject, [name], text, context) do
    case Enum.find(subject.fields, &(&1.name == String.downcase(name))) do
      %Field{hidden_choices: hidden} = field when hidden != nil ->
        hidden_text?(field, hidden.(context), String.downcase(text), context)

      _other ->
        false
    end
  end

  defp hidden_choice?(_subject, _path, _text, _context), do: false

  # A team admin sees every value, so their choices hold the hidden ones' labels.
  defp hidden_text?(field, hidden, lower, context) do
    %{context | team_admin?: true}
    |> field.choices.()
    |> Enum.any?(fn {label, value} ->
      value in hidden and lower in [String.downcase(label), value]
    end)
  end

  defp field_paths({:field, path, args, _line}), do: [path | field_paths(args)]
  defp field_paths(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> field_paths()
  defp field_paths(list) when is_list(list), do: Enum.flat_map(list, &field_paths/1)
  defp field_paths(_other), do: []

  defp hidden_path?(subject, path, context) do
    case Enum.map(path, &String.downcase/1) do
      [name] -> hidden_field?(subject, name, context)
      [parent, name] -> hidden_parent_field?(subject, parent, name, context)
      _other -> false
    end
  end

  defp hidden_parent_field?(subject, parent, name, context) do
    case Map.fetch(subject.parents, parent) do
      {:ok, {subject_name, _fk}} -> hidden_field?(subject(subject_name), name, context)
      :error -> false
    end
  end

  defp hidden_field?(subject, "`" <> _ = name, context) do
    case CustomFields.find(context, subject.name, name) do
      nil -> false
      field -> not readable?(field, context)
    end
  end

  defp hidden_field?(subject, name, context) do
    case Enum.find(subject.fields, &(&1.name == name)) do
      nil -> false
      field -> not readable?(field, context)
    end
  end

  defp id, do: %Field{name: "id", label: "ID", type: :number, column: :id, hidden: true}

  # A field named for its column in the subject's rows.
  defp text(column, label, about \\ nil), do: plain(column, label, :text, about: about)
  defp number(column, label, about), do: plain(column, label, :number, about: about)
  defp money(column, label, about), do: plain(column, label, :money, about: about)
  defp date(column, label), do: plain(column, label, :date, [])
  defp hours(column, label, about), do: plain(column, label, :hours, about: about)
  defp bool(column, label, about \\ nil), do: plain(column, label, :bool, about: about)
  defp list(column, label, choices), do: plain(column, label, :list, choices: choices)

  # A field that is a rule's own query of ids: true for the rows it keeps.
  defp rule(name, label, about, query),
    do: %Field{name: name, label: label, type: :bool, about: about, query: query}

  defp plain(column, label, type, attrs) do
    struct!(
      Field,
      [name: Atom.to_string(column), label: label, type: type, column: column] ++ attrs
    )
  end

  defp record(name, label, kind, column),
    do: %Field{name: name, label: label, type: {:record, kind}, column: column, id_column: :id}

  defp parent(name, label, kind),
    do: %Field{name: name, label: label, type: {:record, kind}, parent: name}

  # The glossary's words for D4H's values.
  defp activity_kinds,
    do: [{"Incident", "incident"}, {"Exercise", "exercise"}, {"Event", "event"}]

  defp milestone_kinds,
    do: [{"Hours", "hours"}, {"Years", "years"}, {"Incidents", "incidents"}]

  defp statuses,
    do: [
      {"Attended", "attended"},
      {"Signed up", "signed_up"},
      {"Absent", "absent"},
      {"Can't make it", "cant_make_it"},
      {"No reply", "no_reply"}
    ]

  defp check_answers,
    do: [
      {"OK", "ok"},
      {"Problem", "problem"},
      {"Skipped", "skip"},
      {"Here", "here"},
      {"Missing", "missing"}
    ]

  # Away's text names its period; a report's choice is Away alone. A member reads Away as
  # Active (Standing.visible/2), so to them there is no Away (#784).
  defp standings(context) do
    hidden = hidden_standings(context)

    for standing <- Standing.order(),
        value = Atom.to_string(standing),
        value not in hidden,
        do: {if(standing == :away, do: "Away", else: Standing.text(standing)), value}
  end

  defp hidden_standings(%Context{team_admin?: true}), do: []
  defp hidden_standings(%Context{team_admin?: false}), do: ["away"]

  @doc "The team's tags' titles, as choices."
  def tag_titles(%Context{tags: tags}), do: tags

  @doc "The team's tags' titles in `repo`, as choices, read once for a page's Context (#784)."
  def read_tag_titles(%Team{} = team, repo),
    do: titles(from(t in Tag, where: t.team_id == ^team.id, select: t.title), repo)

  defp group_titles(%Context{team: team, repo: repo}),
    do: titles(from(g in Group, where: g.team_id == ^team.id, select: g.title), repo)

  defp qualification_titles(%Context{team: team, repo: repo}),
    do: titles(from(q in Qualification, where: q.team_id == ^team.id, select: q.title), repo)

  defp equipment_kinds(%Context{team: team, repo: repo}),
    do:
      titles(
        from(e in EquipmentItem,
          where: e.team_id == ^team.id and not is_nil(e.kind),
          select: e.kind
        ),
        repo
      )

  defp titles(query, repo),
    do:
      query
      |> distinct(true)
      |> repo.all()
      |> Enum.sort_by(&String.downcase/1)
      |> Enum.map(&{&1, &1})

  # Each source selects its subject's columns, scoped to the team.

  # ABCSize skips what sits inside a select, and these columns were one until #784.
  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  defp activities(%Context{team: team, hours_tags: hours_tags, now: now} = context) do
    %Source{
      query:
        Activity
        |> from(as: :activity)
        |> where([a], a.team_id == ^team.id)
        |> Activity.not_deleted(),
      joins: activity_joins(context),
      needs: %{
        attended_count: [:attended],
        signed_up_count: [:attending],
        attended_hours: [:attended],
        duration: [:logged],
        chore: [:logged]
      },
      fields: %{
        id: dynamic([a], a.id),
        title: dynamic([a], a.title),
        ref_id: dynamic([a], a.ref_id),
        kind: dynamic([a], a.activity_kind),
        started_at: dynamic([a], a.started_at),
        finished_at: dynamic([a], a.finished_at),
        # Activity.state/2's :finished, as of the context's now (#995).
        finished: dynamic([a], a.finished_at <= ^now),
        published: dynamic([a], a.is_published),
        tags: dynamic([a], a.tags),
        hours_tag_count: Activity.hours_tag_count_dynamic(hours_tags),
        attendance_sent: dynamic([a], not is_nil(a.attendance_sent_at)),
        attended_count: dynamic([attended: t], coalesce(t.count, 0)),
        attended_hours: dynamic([attended: t], coalesce(t.minutes, 0)),
        signed_up_count: dynamic([attending: t], coalesce(t.count, 0)),
        enough_at: dynamic([a], a.enough_at),
        full_at: dynamic([a], a.full_at),
        tracking_number: dynamic([a], a.tracking_number),
        description: dynamic([a], a.description),
        address: dynamic([a], a.address),
        place:
          dynamic(
            [a],
            fragment("NULLIF(NULLIF(?, ''), ?)", a.coordinate, ^Activity.null_island())
          ),
        duration: Activity.duration_dynamic(),
        chore: Activity.logged_dynamic(),
        custom_values: dynamic([a], a.custom_values)
      }
    }
  end

  defp activity_joins(%Context{team: team, now: now}) do
    attended =
      now
      |> Attendance.attended()
      |> where([activity: a], a.team_id == ^team.id)
      |> group_by([r], r.activity_id)
      |> select(
        ^%{
          activity_id: dynamic([r], r.activity_id),
          count: dynamic([r], count(r.member_id, :distinct)),
          minutes: dynamic([r], sum(^Attendance.minutes_dynamic()))
        }
      )

    %{
      attended:
        &join(&1, :left, [a], t in subquery(attended), as: :attended, on: t.activity_id == a.id),
      attending:
        &join(&1, :left, [a], t in subquery(Attendance.attending_counts(team)),
          as: :attending,
          on: t.activity_id == a.id
        ),
      logged: &Activity.join_logged(&1, team.id)
    }
  end

  # `km` is the row's trip on Travel (#230), keyed by D4H's attendance id. One dynamic
  # per column, as activities/1 has.
  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  defp attendance(%Context{team: team, now: now}) do
    query =
      from(r in Attendance,
        join: a in assoc(r, :activity),
        as: :activity,
        join: m in assoc(r, :member),
        where: a.team_id == ^team.id and m.team_id == ^team.id and is_nil(a.deleted_at)
      )

    %Source{
      query: query,
      joins: %{trip: &join_trip(&1, team)},
      needs: %{km: [:trip]},
      fields: %{
        id: dynamic([r], r.id),
        member_id: dynamic([r], r.member_id),
        activity_id: dynamic([r], r.activity_id),
        status: Attendance.status_word_dynamic(now),
        started_at: dynamic([r, activity: a], coalesce(r.started_at, a.started_at)),
        finished_at: dynamic([r, activity: a], coalesce(r.finished_at, a.finished_at)),
        hours: Attendance.minutes_dynamic(),
        km: dynamic([trip: t], t.km),
        replied_at: dynamic([r], r.replied_at)
      }
    }
  end

  defp join_trip(query, team) do
    join(query, :left, [r], t in Trip,
      as: :trip,
      on:
        t.team_id == ^team.id and t.activity_id == r.activity_id and
          t.d4h_attendance_id == r.d4h_attendance_id
    )
  end

  # One dynamic per column, as activities/1 has.
  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  defp members(%Context{team: team, now: now} = context) do
    %Source{
      query: where(Member, [m], m.team_id == ^team.id),
      joins: member_joins(context),
      needs: %{
        standing: [:standing],
        groups: [:groups],
        qualifications: [:awards],
        last_attended: [:last],
        id_card: [:card],
        id_card_link: [:card],
        id_card_issued: [:card]
      },
      fields: %{
        id: dynamic([m], m.id),
        name: dynamic([m], m.name),
        ref_id: dynamic([m], m.ref_id),
        position: dynamic([m], m.position),
        joined_at: dynamic([m], m.joined_at),
        standing: Standing.visible_dynamic(now, context.team_admin?),
        counted: Member.counted_dynamic(),
        person: dynamic([m], not m.not_a_person),
        groups: dynamic([groups: g], g.titles),
        qualifications: dynamic([awards: q], q.titles),
        last_attended: dynamic([last: l], l.last_attended_at),
        left_at: dynamic([m], m.left_at),
        current: Member.current_dynamic(now),
        email: dynamic([m], m.email),
        mobile: dynamic([m], m.phone),
        address: dynamic([m], m.address),
        id_card: dynamic([card: c], c.code),
        id_card_link:
          dynamic([card: c], fragment("? || '/' || ?", ^Web.VerifyHost.url(), c.code)),
        id_card_issued: dynamic([card: c], c.issued_at),
        has_photo: dynamic([m], m.has_photo),
        photo: photo_dynamic(),
        custom_values: dynamic([m], m.custom_values)
      }
    }
  end

  # "id:version" for a member with a photo, version 0 when SAR Duty never changed it, and
  # "id:" for one without: Runner reads it back as App.Report.Photo, which the cell and
  # the CSV turn into the photo's path (#1177).
  defp photo_dynamic,
    do:
      dynamic(
        [m],
        fragment(
          "?::text || ':' || CASE WHEN ? THEN coalesce(extract(epoch from ?)::bigint, 0)::text ELSE '' END",
          m.id,
          m.has_photo,
          m.photo_changed_at
        )
      )

  defp member_joins(%Context{team: team, now: now, today: today}) do
    groups =
      from(gm in GroupMember,
        join: g in assoc(gm, :group),
        where: g.team_id == ^team.id,
        group_by: gm.member_id,
        select: %{
          member_id: gm.member_id,
          titles: fragment("jsonb_agg(DISTINCT ?)", g.title)
        }
      )

    qualifications =
      MemberQualificationAward
      |> where(^MemberQualificationAward.active_dynamic(now))
      |> join(:inner, [aw], q in assoc(aw, :qualification))
      |> where([_aw, q], q.team_id == ^team.id)
      |> group_by([aw], aw.member_id)
      |> select([aw, q], %{
        member_id: aw.member_id,
        titles: fragment("jsonb_agg(DISTINCT ?)", q.title)
      })

    %{
      standing: &Standing.join(&1, team, today),
      last:
        &join(&1, :left, [m], l in subquery(Member.last_attended_query(team, now)),
          as: :last,
          on: l.member_id == m.id
        ),
      groups: &join(&1, :left, [m], g in subquery(groups), as: :groups, on: g.member_id == m.id),
      card:
        &join(&1, :left, [m], c in subquery(MemberCard.live_query(team)),
          as: :card,
          on: c.member_id == m.id
        ),
      awards:
        &join(&1, :left, [m], q in subquery(qualifications), as: :awards, on: q.member_id == m.id)
    }
  end

  defp awards(%Context{team: team, now: now}) do
    MemberQualificationAward
    |> join(:inner, [aw], q in assoc(aw, :qualification))
    |> join(:inner, [aw], m in assoc(aw, :member))
    |> where([_aw, q, m], q.team_id == ^team.id and m.team_id == ^team.id)
    |> select(
      ^%{
        id: dynamic([aw], aw.id),
        member_id: dynamic([aw], aw.member_id),
        qualification_id: dynamic([aw], aw.qualification_id),
        starts_at: dynamic([aw], aw.starts_at),
        ends_at: dynamic([aw], aw.ends_at),
        current: MemberQualificationAward.active_dynamic(now)
      }
    )
  end

  defp qualifications(%Context{team: team}) do
    from(q in Qualification,
      where: q.team_id == ^team.id,
      select: %{id: q.id, title: q.title, expires_months: q.expires_months_default}
    )
  end

  defp equipment(%Context{team: team}) do
    from(e in EquipmentItem,
      where: e.team_id == ^team.id,
      select: %{
        id: e.id,
        title: e.title,
        type: e.item_type,
        kind: e.kind,
        status: e.status,
        barcode: e.barcode,
        serial: e.serial,
        brand: e.brand,
        model: e.model,
        location: e.location_title,
        expires_at: e.expires_at,
        member_id: e.member_id,
        custom_values: e.custom_values,
        cost_per_km: fragment("? / 100.0", e.cost_per_km_cents),
        cost_per_hour: fragment("? / 100.0", e.cost_per_hour_cents),
        cost_per_use: fragment("? / 100.0", e.cost_per_use_cents)
      }
    )
  end

  # `distance` is whole km: the adapter turns D4H's meters into km.
  defp equipment_use(%Context{team: team}) do
    from(u in EquipmentUsage,
      join: a in assoc(u, :activity),
      where: u.team_id == ^team.id and a.team_id == ^team.id and is_nil(a.deleted_at),
      select: %{
        id: u.id,
        activity_id: u.activity_id,
        equipment_item_id: u.equipment_item_id,
        hours: u.minutes,
        km: u.distance,
        quantity: u.used
      }
    )
  end

  # `check_id` is for the date's link (App.Report.Compiler), in problems/1 too.
  defp checks(%Context{team: team}) do
    %Source{
      query: where(Check, [c], c.team_id == ^team.id),
      joins: %{
        answers:
          &join(&1, :left, [c], t in subquery(Check.answer_counts_query(team)),
            as: :answers,
            on: t.check_id == c.id
          )
      },
      needs: %{problem_count: [:answers], skipped_count: [:answers]},
      fields: %{
        id: dynamic([c], c.id),
        check_id: dynamic([c], c.id),
        equipment_item_id: dynamic([c], c.equipment_item_id),
        member_id: dynamic([c], c.member_id),
        checked_at: dynamic([c], c.inserted_at),
        checklist: dynamic([c], c.checklist_name),
        problem_count: dynamic([answers: t], coalesce(t.problems, 0)),
        skipped_count: dynamic([answers: t], coalesce(t.skipped, 0)),
        readings: Check.readings_dynamic()
      }
    }
  end

  defp check_lines(%Context{team: team}) do
    from(a in CheckAnswer,
      join: c in assoc(a, :check),
      where: a.team_id == ^team.id and c.team_id == ^team.id and not a.heading,
      select: %{
        id: a.id,
        equipment_item_id: c.equipment_item_id,
        member_id: c.member_id,
        checked_at: c.inserted_at,
        checklist: c.checklist_name,
        line: a.text,
        answer: a.answer,
        note: a.note
      }
    )
  end

  # A Missing answer's problem keeps an empty note when nobody wrote one.
  defp problems(%Context{team: team}) do
    from(p in EquipmentProblem,
      join: c in assoc(p, :check),
      where: p.team_id == ^team.id and c.team_id == ^team.id,
      select: %{
        id: p.id,
        check_id: p.check_id,
        equipment_item_id: p.equipment_item_id,
        member_id: c.member_id,
        opened_at: p.inserted_at,
        line: p.line_text,
        note: fragment("NULLIF(?, '')", p.note),
        checklist: c.checklist_name,
        closed_at: p.closed_at,
        closed_as: p.closed_as
      }
    )
  end

  defp groups(%Context{team: team, now: now}) do
    current =
      from(gm in GroupMember,
        join: m in assoc(gm, :member),
        as: :member,
        where: m.team_id == ^team.id,
        group_by: gm.group_id,
        select: %{group_id: gm.group_id, count: count(gm.member_id, :distinct)}
      )

    current = where(current, ^Member.current_dynamic(now, :member))

    from(g in Group,
      where: g.team_id == ^team.id,
      left_join: c in subquery(current),
      on: c.group_id == g.id,
      select: %{id: g.id, title: g.title, member_count: coalesce(c.count, 0)}
    )
  end

  # Worked out in SQL from attendance, joined days, and away periods, as raw SQL: the
  # query's CTEs and local days aren't an Ecto query.
  defp milestones(%Context{team: team, now: now, repo: repo}),
    do: {:sql, Milestone.query(team, now, repo: repo)}

  # Counted in Elixir, so the rows reach SQL as one JSON parameter.
  defp tax_credit_hours(%Context{team: team, now: now, repo: repo} = context) do
    rows =
      (context.tax_credit_hours || CountTaxCreditHours.by_year(team, now, repo))
      |> Enum.with_index(1)
      |> Enum.map(fn {h, i} ->
        [i, h.member_id, h.year, h.primary_minutes, h.secondary_minutes, h.total_minutes]
      end)

    from(
      h in fragment(
        "SELECT (value->>0)::bigint AS id, (value->>1)::bigint AS member_id, (value->>2)::integer AS year, (value->>3)::integer AS \"primary\", (value->>4)::integer AS secondary, (value->>5)::integer AS total FROM jsonb_array_elements(?::text::jsonb)",
        ^Jason.encode!(rows)
      ),
      select: %{
        id: h.id,
        member_id: h.member_id,
        year: h.year,
        primary: h.primary,
        secondary: h.secondary,
        total: h.total
      }
    )
  end

  # The team's one row.
  defp team(%Context{team: team}) do
    from(t in Team,
      where: t.id == ^team.id,
      select: %{
        id: t.id,
        name: t.name,
        legal_name: t.legal_name,
        mailing_address: t.mailing_address,
        city: t.city,
        postal_code: t.postal_code,
        signer: t.authorized_by_name,
        signer_title: t.authorized_by_title,
        signer_phone: t.authorized_by_phone,
        signer_email: t.authorized_by_email
      }
    )
  end

  # The team's organization, or no row when it has none. Never its logo.
  defp organization(%Context{team: team}) do
    from(o in Organization,
      join: t in Team,
      on: t.organization_id == o.id,
      where: t.id == ^team.id,
      select: %{id: o.id, name: o.name, short_name: o.short_name, website: o.website}
    )
  end

  # Rules' own queries of ids, each scoped to the team.

  defp team_activities(team),
    do: Activity |> where([a], a.team_id == ^team.id) |> select([a], a.id)

  defp team_members(team), do: Member |> where([m], m.team_id == ^team.id) |> select([m], m.id)

  defp recent(%Context{team: team, now: now, timezone: timezone}, []),
    do: team |> team_activities() |> Activity.finished_recently(now, timezone)

  defp missing_fields(%Context{team: team}, []),
    do: team |> team_activities() |> Activity.missing_required_fields()

  # The members whose attendance clock is older than `days`, as Needs attention counts.
  defp not_seen(%Context{team: team, now: now}, [days]),
    do: Member |> Member.not_seen_query(team, days, now) |> select([m], m.id)

  defp on_team(%Context{team: team, now: now, timezone: timezone}, [period]),
    do: team |> team_members() |> Member.on_team_query(period, timezone, now)

  defp in_group(%Context{team: team}, ["all"]), do: team_members(team)

  # The group's id, as its menu's value: Value.pick/4 has checked it's one of the team's.
  defp in_group(%Context{team: team}, [group_id]),
    do: GroupMember.member_ids_query(team.id, String.to_integer(group_id))

  defp details_missing(%Context{team: team, now: now}, []),
    do: team |> team_members() |> Member.details_missing_query(now)

  defp shares_email(%Context{team: team, now: now}, []),
    do: team |> team_members() |> Member.shares_email_query(now)

  defp photo_waiting(%Context{team: team}, []),
    do:
      where(team_members(team), [m], m.id in subquery(MemberPhoto.waiting_member_ids_query(team)))

  defp holds_items(%Context{team: team}, []),
    do: where(team_members(team), [m], m.id in subquery(EquipmentItem.holder_ids_query(team)))

  defp access(%Context{team: team}, [], access?),
    do: team |> team_members() |> Member.d4h_access_query(access?)

  # A month is whole on the same day of the month, or on the last day of a shorter one, as
  # Date.shift/2 counts anniversaries.
  defp on_team_sql(table, months, %Context{} = context) do
    current = context.team |> team_members() |> Member.current_query(context.now)
    {current_sql, params} = SQL.from_query(current, context.repo)
    joined = [LocalTime.local("m.joined_at", context.timezone), "::date"]
    left = [LocalTime.local("m.left_at", context.timezone), "::date"]

    {[
       "(SELECT greatest(0, (EXTRACT(YEAR FROM t.e) - EXTRACT(YEAR FROM t.j)) * 12",
       " + EXTRACT(MONTH FROM t.e) - EXTRACT(MONTH FROM t.j)",
       " - (EXTRACT(DAY FROM t.e) < EXTRACT(DAY FROM t.j) AND EXTRACT(DAY FROM t.e + 1) <> 1)::integer)::integer",
       " / #{months} FROM (SELECT ",
       joined,
       " AS j, CASE WHEN m.id IN (",
       current_sql,
       ") THEN ?::date ELSE ",
       left,
       " END AS e FROM members AS m WHERE m.id = ",
       table,
       ".\"id\") AS t WHERE t.j IS NOT NULL AND t.e IS NOT NULL)"
     ], Enum.concat(params, [context.today])}
  end

  defp days_open_sql(table, [], %Context{timezone: timezone, today: today}) do
    opened = table |> SQL.column(:opened_at) |> LocalTime.local(timezone)
    closed = table |> SQL.column(:closed_at) |> LocalTime.local(timezone)

    {["(COALESCE(", closed, "::date, ?::date) - ", opened, "::date)"], [today]}
  end

  # A member's attended activities or minutes in a period, with a tag: 0 for none.
  defp totals_sql(table, [period, tag], %Context{team: team, now: now, repo: repo}, key) do
    query = from(t in subquery(Attendance.member_totals_query(team, period, tag, now)), select: t)
    {sql, params} = SQL.from_query(query, repo)
    column = Atom.to_string(key)

    {[
       "COALESCE((SELECT t.\"",
       column,
       "\" FROM (",
       sql,
       ") AS t WHERE t.\"member_id\" = ",
       table,
       ".\"id\"), 0)"
     ], params}
  end

  defp reached_in_sql(_table, ["all"], _context), do: {"true", []}

  defp reached_in_sql(table, [period], %Context{timezone: timezone, now: now}) do
    {start, finish} = Service.Period.bounds(period, timezone, now)
    column = SQL.column(table, :reached)
    {["(", column, " >= ?::timestamp AND ", column, " < ?::timestamp)"], [start, finish]}
  end
end
