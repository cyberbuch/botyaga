defmodule Botyaga.Companies.ArchiveImport do
  @moduledoc """
  Импорт на архив (ZIP от `Archive`) в нова фирма. Пресъздава данните с пълен
  remap на ID-та: всяка таблица се вмъква по зависимостите, а `_id` колоните се
  пренасочват към новите ID. Само superadmin (виж контролера).
  """

  import Ecto.Query

  alias Botyaga.{Companies, Repo}

  @identifier ~r/^[a-z_][a-z0-9_]*$/

  # колона → таблица, към която сочи (за remap на ID)
  @ref %{
    "counterpart_id" => "counterparts",
    "product_id" => "products",
    "output_product_id" => "products",
    "account_id" => "accounts",
    "inventory_account_id" => "accounts",
    "revenue_account_id" => "accounts",
    "expense_account_id" => "accounts",
    "offset_account_id" => "accounts",
    "clearing_account_id" => "accounts",
    "vat_account_id" => "accounts",
    "counterpart_account_id" => "accounts",
    "gl_account_id" => "accounts",
    "buffer_account_id" => "accounts",
    "asset_account_id" => "accounts",
    "depreciation_account_id" => "accounts",
    "materials_account_id" => "accounts",
    "production_account_id" => "accounts",
    "location_id" => "company_locations",
    "from_location_id" => "company_locations",
    "to_location_id" => "company_locations",
    "invoice_id" => "invoices",
    "original_invoice_id" => "invoices",
    "sale_invoice_id" => "invoices",
    "invoice_line_id" => "invoice_lines",
    "entry_id" => "journal_entries",
    "journal_entry_id" => "journal_entries",
    "order_id" => "production_orders",
    "recipe_id" => "recipes",
    "card_id" => "production_cards",
    "kit_id" => "kits",
    "protocol_id" => "margin_protocols",
    "report_id" => "oss_reports",
    "correction_of_id" => "oss_reports",
    "distribution_id" => "dividend_distributions",
    "beneficial_owner_id" => "beneficial_owners",
    "asset_id" => "fixed_assets",
    "category_id" => "fixed_asset_categories",
    "bank_account_id" => "bank_accounts"
  }

  # полиморфен doc_id → родител по таблица
  @doc_ref %{
    "material_issue_lines" => "material_issues",
    "internal_doc_lines" => "internal_docs",
    "production_receipt_lines" => "production_receipts",
    "production_receipt_allocations" => "production_receipts"
  }

  @attach_doc %{
    "invoice" => "invoices",
    "production_order" => "production_orders",
    "production_receipt" => "production_receipts",
    "kit" => "kits",
    "material_issue" => "material_issues",
    "internal_doc" => "internal_docs"
  }

  @skip ["companies", "attachments", "user_companies"]

  def import(zip, actor, opts \\ %{}) do
    with {:ok, files} <- :zip.unzip(zip, [:memory]),
         {:ok, data} <- fetch_data(files),
         {:ok, target} <- create_target(data, actor, opts) do
      wipe_seed(target.id)
      nodes = Map.keys(data) -- @skip
      nodes = Enum.filter(nodes, &valid?/1)
      ordered = order(nodes, deps(nodes, data), [])
      id_maps = %{}
      types = column_types()

      {id_maps, counts} =
        Enum.reduce(ordered, {id_maps, %{}}, fn table, {maps, counts} ->
          {maps2, n} = insert_table(table, data[table] || [], target.id, maps, types)
          {maps2, Map.put(counts, table, n)}
        end)

      att = import_attachments(files, target.id, id_maps)
      {:ok, _} = Botyaga.Stock.Replay.rebuild(target.id, "9999-12-31")
      {:ok, %{company: target, counts: counts, attachments: att}}
    end
  end

  defp fetch_data(files) do
    case Enum.find(files, fn {n, _} -> to_string(n) == "data.json" end) do
      {_n, bin} -> {:ok, Jason.decode!(bin)}
      nil -> {:error, {422, "архивът няма data.json"}}
    end
  end

  defp create_target(data, actor, opts) do
    source = hd(data["companies"] || [%{}])

    params = %{
      "name" => opts["name"] || "#{source["name"] || "Фирма"} (импорт)",
      "eik" => opts["eik"] || source["eik"],
      "vat_number" => source["vat_number"] || "",
      "is_vat_registered" => source["is_vat_registered"] || 0
    }

    case Companies.create(params, actor) do
      {:ok, company, _seeded} -> {:ok, company}
      {:error, :forbidden} -> {:error, {403, "импортът е за супер администратор"}}
      {:error, {status, detail}} -> {:error, {status, detail}}
    end
  end

  defp wipe_seed(company_id) do
    Repo.delete_all(from(a in Botyaga.Catalog.Account, where: a.company_id == ^company_id))
    Repo.delete_all(from(o in Botyaga.Vat.Operation, where: o.company_id == ^company_id))
  end

  defp deps(nodes, data) do
    node_set = MapSet.new(nodes)

    Map.new(nodes, fn table ->
      row =
        case data[table] || [] do
          [r | _] -> r
          _ -> %{}
        end

      refs =
        for {col, _v} <- row, Map.has_key?(@ref, col), do: @ref[col]

      refs =
        case Map.get(@doc_ref, table) do
          nil -> refs
          parent -> [parent | refs]
        end

      set =
        refs
        |> Enum.filter(&(&1 != table and MapSet.member?(node_set, &1)))
        |> MapSet.new()

      {table, set}
    end)
  end

  defp order([], _deps, acc), do: acc

  defp order(nodes, deps, acc) do
    ready = Enum.filter(nodes, fn t -> MapSet.size(Map.get(deps, t, MapSet.new())) == 0 end)

    case ready do
      [] ->
        acc ++ nodes

      _ ->
        rest = nodes -- ready
        ready_set = MapSet.new(ready)
        deps2 = Map.new(rest, fn t -> {t, MapSet.difference(deps[t], ready_set)} end)
        order(rest, deps2, acc ++ ready)
    end
  end

  defp insert_table(table, rows, target_id, maps, types) do
    col_types = Map.get(types, table, %{})

    Enum.reduce(rows, {maps, 0}, fn row, {maps, n} ->
      old_id = row["id"]
      cols = (Map.keys(row) -- ["id"]) |> Enum.filter(&valid?/1)
      values = Enum.map(cols, fn col -> str_val(remap(table, col, row[col], target_id, maps)) end)

      ph =
        Enum.map_join(Enum.with_index(cols, 1), ",", fn {col, i} ->
          "$#{i}::text::#{cast_type(Map.get(col_types, col))}"
        end)

      sql = "INSERT INTO #{table} (#{Enum.join(cols, ",")}) VALUES (#{ph}) RETURNING id"
      [new_id] = Repo.query!(sql, values).rows |> hd()
      maps2 = Map.update(maps, table, %{old_id => new_id}, &Map.put(&1, old_id, new_id))
      {maps2, n + 1}
    end)
  end

  defp column_types do
    Repo.query!(
      "SELECT table_name, column_name, data_type FROM information_schema.columns WHERE table_schema = 'public'"
    ).rows
    |> Enum.reduce(%{}, fn [t, c, dt], acc ->
      Map.update(acc, t, %{c => dt}, &Map.put(&1, c, dt))
    end)
  end

  defp cast_type("bigint"), do: "bigint"
  defp cast_type("integer"), do: "integer"
  defp cast_type("smallint"), do: "smallint"
  defp cast_type("numeric"), do: "numeric"
  defp cast_type("boolean"), do: "boolean"
  defp cast_type("date"), do: "date"
  defp cast_type("timestamp without time zone"), do: "timestamp"
  defp cast_type("timestamp with time zone"), do: "timestamptz"
  defp cast_type("jsonb"), do: "jsonb"
  defp cast_type("json"), do: "json"
  defp cast_type("bytea"), do: "bytea"
  defp cast_type(_), do: "text"

  defp str_val(nil), do: nil
  defp str_val(v) when is_binary(v), do: v
  defp str_val(v) when is_boolean(v), do: if(v, do: "true", else: "false")
  defp str_val(v) when is_integer(v), do: Integer.to_string(v)
  defp str_val(v) when is_float(v), do: Float.to_string(v)
  defp str_val(v), do: to_string(v)

  defp remap(_table, "company_id", _val, target_id, _maps), do: target_id

  defp remap(table, col, val, _target_id, maps) do
    ref = if col == "doc_id", do: Map.get(@doc_ref, table), else: Map.get(@ref, col)

    case ref do
      nil -> val
      ref_table -> lookup(maps, ref_table, val)
    end
  end

  defp lookup(maps, table, val) when is_integer(val) and val > 0 do
    case maps |> Map.get(table, %{}) |> Map.get(val) do
      nil -> val
      new_id -> new_id
    end
  end

  defp lookup(_maps, _table, val), do: val

  defp import_attachments(files, target_id, id_maps) do
    case Enum.find(files, fn {n, _} -> to_string(n) == "attachments.json" end) do
      nil ->
        0

      {_n, bin} ->
        meta = Jason.decode!(bin)

        Enum.reduce(meta, 0, fn m, n ->
          data = file_bytes(files, m["file"])
          doc_id = lookup(id_maps, Map.get(@attach_doc, m["doc_type"], ""), m["doc_id"])

          Repo.insert!(%Botyaga.Attachment{
            company_id: target_id,
            doc_type: m["doc_type"],
            doc_id: doc_id,
            filename: m["filename"],
            content_type: m["content_type"],
            size: m["size"] || byte_size(data),
            data: data
          })

          n + 1
        end)
    end
  end

  defp file_bytes(files, name) do
    case Enum.find(files, fn {n, _} -> to_string(n) == name end) do
      {_n, bin} -> bin
      nil -> ""
    end
  end

  defp valid?(name), do: is_binary(name) and String.match?(name, @identifier)
end
