defmodule Botyaga.Companies.Archive do
  @moduledoc """
  Архив на отделна фирма за напускане на услугата: ZIP със SAF-T XML, JSON на
  всички данни по фирмата и прикачените файлове. Прави се само по поискване и
  само от superadmin (виж контролера). Глобалният `pg_dump` бекъп е отделен.

  JSON се сглобява генерично: таблиците с `company_id` са корени, а дъщерните
  редове се откриват по външните ключове (BFS), без твърд списък от схеми.
  """

  import Ecto.Query

  alias Botyaga.{Attachment, Companies, Repo, Saft}

  @identifier ~r/^[a-z_][a-z0-9_]*$/

  # Дъщерни таблици без company_id и без формален FK constraint (само индекс):
  # дете → {родител-корен, FK колона}. Родителите се зареждат по company_id.
  @children %{
    "invoice_lines" => {"invoices", "invoice_id"},
    "journal_lines" => {"journal_entries", "entry_id"},
    "production_order_lines" => {"production_orders", "order_id"},
    "recipe_lines" => {"recipes", "recipe_id"},
    "kit_lines" => {"kits", "kit_id"},
    "material_issue_lines" => {"material_issues", "doc_id"},
    "internal_doc_lines" => {"internal_docs", "doc_id"},
    "production_receipt_lines" => {"production_receipts", "doc_id"},
    "production_receipt_allocations" => {"production_receipts", "doc_id"},
    "margin_protocol_lines" => {"margin_protocols", "protocol_id"},
    "oss_report_lines" => {"oss_reports", "report_id"},
    "production_card_products" => {"production_cards", "card_id"},
    "inventory_lots" => {"products", "product_id"},
    "fixed_asset_events" => {"fixed_assets", "asset_id"}
  }

  def build(company_id) do
    case Companies.get_company(company_id) do
      nil ->
        {:error, {404, "фирмата не съществува"}}

      company ->
        with {:ok, data} <- dump_data(company_id) do
          {saft, saft_error} = saft_xml(company_id)
          attachments = attachments(company_id)
          manifest = manifest(company, data, attachments, saft_error)
          zip = make_zip(data, saft, saft_error, attachments, manifest)
          stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%d_%H%M%S")
          slug = company.eik || Integer.to_string(company_id)
          {:ok, %{zip: zip, filename: "firma_#{slug}_#{stamp}.zip"}}
        end
    end
  end

  defp dump_data(company_id) do
    data =
      Map.new(company_tables(), fn table ->
        {table,
         query_rows("SELECT row_to_json(t) FROM #{table} t WHERE t.company_id = $1", [company_id])}
      end)

    data =
      Enum.reduce(@children, data, fn {child, {parent, fk}}, acc ->
        if Map.has_key?(acc, parent) and not Map.has_key?(acc, child) do
          ids =
            acc[parent]
            |> Enum.map(&Map.get(&1, "id"))
            |> Enum.reject(&is_nil/1)
            |> Enum.uniq()

          Map.put(acc, child, query_child(child, fk, ids))
        else
          acc
        end
      end)

    company_row =
      query_rows("SELECT row_to_json(t) FROM companies t WHERE t.id = $1", [company_id])

    {:ok, Map.put(data, "companies", company_row)}
  end

  defp company_tables do
    Repo.query!(
      "SELECT DISTINCT table_name FROM information_schema.columns " <>
        "WHERE table_schema = 'public' AND column_name = 'company_id'"
    ).rows
    |> Enum.map(&hd/1)
    |> Enum.filter(&valid?/1)
    |> Enum.reject(&(&1 == "attachments"))
  end

  defp query_child(_child, _fk, []), do: []

  defp query_child(child, fk, ids) do
    ph = Enum.map_join(1..length(ids), ",", fn i -> "$#{i}" end)
    query_rows("SELECT row_to_json(t) FROM #{child} t WHERE #{fk} IN (#{ph})", ids)
  end

  defp query_rows(sql, params) do
    Repo.query!(sql, params).rows
    |> Enum.map(fn [row] -> if(is_binary(row), do: Jason.decode!(row), else: row) end)
  end

  defp valid?(name), do: is_binary(name) and String.match?(name, @identifier)

  defp attachments(company_id) do
    Repo.all(from(a in Attachment, where: a.company_id == ^company_id, order_by: [asc: a.id]))
  end

  defp saft_xml(company_id) do
    period = Date.utc_today() |> Date.beginning_of_month() |> Date.to_iso8601()

    params = %{
      "period" => period,
      "mode" => "ondemand",
      "date_from" => "2000-01-01",
      "date_to" => "2099-12-31"
    }

    case Saft.export(company_id, params) do
      {:ok, %{xml: xml}} -> {xml, nil}
      {:error, {_status, msg}} -> {nil, msg}
      {:error, msg} when is_binary(msg) -> {nil, msg}
    end
  end

  defp manifest(company, data, attachments, saft_error) do
    %{
      "format" => "botyaga-company-archive-v1",
      "generated_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "company" => %{
        "id" => company.id,
        "name" => company.name,
        "eik" => company.eik,
        "vat_number" => company.vat_number
      },
      "tables" => Map.new(data, fn {t, rows} -> {t, length(rows)} end),
      "attachments" => length(attachments),
      "saft" => if(saft_error, do: "error: #{saft_error}", else: "included")
    }
  end

  defp make_zip(data, saft, saft_error, attachments, manifest) do
    attach_meta =
      Enum.map(attachments, fn a ->
        %{
          "id" => a.id,
          "doc_type" => a.doc_type,
          "doc_id" => a.doc_id,
          "filename" => a.filename,
          "content_type" => a.content_type,
          "size" => a.size,
          "file" => "attachments/#{a.id}_#{a.filename}"
        }
      end)

    files =
      [
        {"manifest.json", Jason.encode!(manifest)},
        {"data.json", Jason.encode!(data)},
        {"attachments.json", Jason.encode!(attach_meta)}
      ] ++
        if(saft, do: [{"saft.xml", saft}], else: []) ++
        if(saft_error, do: [{"saft-export-error.txt", saft_error}], else: []) ++
        Enum.map(attachments, fn a ->
          {"attachments/#{a.id}_#{a.filename}", a.data || ""}
        end)

    files = Enum.map(files, fn {name, content} -> {String.to_charlist(name), content} end)
    {:ok, {_name, bin}} = :zip.create(~c"company-archive.zip", files, [:memory])
    bin
  end
end
