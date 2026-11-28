defmodule BotyagaWeb.CompanyArchiveTest do
  use BotyagaWeb.ConnCase, async: false

  alias Botyaga.{Access, Accounts, Attachment, Companies, Repo}

  setup do
    super = superadmin()

    {:ok, company, _seeded} =
      Companies.create(%{"name" => "Архив ООД", "eik" => "207123456"}, super)

    Companies.set_active(super.username, company.id)
    conn = auth_conn(build_conn(), super)

    cp =
      json_response(
        post(conn, "/v1/counterparts", %{"name" => "Доставчик", "eik" => "111222333"}),
        201
      )

    accounts = json_response(get(conn, "/v1/accounts?limit=500"), 200)["items"]
    bn = Map.new(accounts, &{&1["number"], &1["id"]})

    prod =
      json_response(
        post(conn, "/v1/products", %{
          "name" => "Стока",
          "product_type" => "30",
          "is_inventory" => true,
          "inventory_account_id" => bn["302"],
          "revenue_account_id" => bn["702"]
        }),
        201
      )

    inv =
      json_response(
        post(conn, "/v1/invoices", %{
          "direction" => "in",
          "number" => "P-1",
          "issue_date" => "2026-01-01",
          "counterpart_id" => cp["id"],
          "lines" => [
            %{
              "product_id" => prod["id"],
              "description" => "Покупка",
              "quantity" => "10",
              "unit_price" => "100.00",
              "vat_rate" => "20",
              "net_amount" => "1000.00",
              "vat_amount" => "200.00",
              "total_amount" => "1200.00"
            }
          ]
        }),
        201
      )

    post(conn, "/v1/invoices/#{inv["id"]}/post", %{})

    Repo.insert!(%Attachment{
      company_id: company.id,
      doc_type: "invoice",
      doc_id: inv["id"],
      filename: "бележка.txt",
      content_type: "text/plain",
      size: 5,
      data: "hello"
    })

    {:ok, conn: conn, company: company, super: super}
  end

  defp entry(files, name) do
    files |> Enum.find(fn {n, _} -> to_string(n) == name end) |> elem(1)
  end

  test "superadmin сваля ZIP архив (SAF-T + JSON + прикачени)", %{conn: conn, company: company} do
    conn = get(conn, "/v1/companies/#{company.id}/archive")
    assert response(conn, 200)
    assert get_resp_header(conn, "content-type") == ["application/zip"]
    [disp] = get_resp_header(conn, "content-disposition")
    assert disp =~ "attachment"
    assert disp =~ ".zip"

    {:ok, files} = :zip.unzip(response(conn, 200), [:memory])
    names = Enum.map(files, fn {n, _} -> to_string(n) end)

    assert "manifest.json" in names
    assert "data.json" in names
    assert "attachments.json" in names
    assert "saft.xml" in names
    assert Enum.any?(names, &String.contains?(&1, "бележка.txt"))

    data = files |> entry("data.json") |> Jason.decode!()
    assert Map.has_key?(data, "companies")
    assert Map.has_key?(data, "counterparts")
    assert Map.has_key?(data, "invoices")
    assert Map.has_key?(data, "invoice_lines")
    assert length(data["invoice_lines"]) == 1

    manifest = files |> entry("manifest.json") |> Jason.decode!()
    assert manifest["company"]["eik"] == "207123456"
    assert manifest["attachments"] == 1

    meta = files |> entry("attachments.json") |> Jason.decode!()
    assert length(meta) == 1
    assert hd(meta)["filename"] == "бележка.txt"
  end

  test "администратор на фирма не може да архивира (403)", %{company: company} do
    {:ok, user} = Accounts.create_user("арх@baga.example", "Арх", "парола-123")
    {:ok, role_id} = Access.role_id_by_name(Access.role_admin())
    Access.grant(user.id, company.id, role_id)
    Companies.set_active(user.username, company.id)

    conn =
      build_conn()
      |> auth_conn(user)
      |> get("/v1/companies/#{company.id}/archive")

    assert json_response(conn, 403)["detail"] == "архивът на фирма е за супер администратор"
  end

  test "несъществуваща фирма → 404", %{conn: conn} do
    conn = get(conn, "/v1/companies/999999/archive")
    assert json_response(conn, 404)["detail"] == "фирмата не съществува"
  end

  test "експорт → импорт в друга фирма възстановява данните", %{
    conn: conn,
    company: company,
    super: super
  } do
    zip = response(get(conn, "/v1/companies/#{company.id}/archive"), 200)

    imp =
      json_response(
        post(conn, "/v1/companies/import-archive", %{
          "content_base64" => Base.encode64(zip),
          "name" => "Импорт ООД",
          "eik" => "207666777"
        }),
        201
      )

    new_id = imp["company"]["id"]
    assert imp["company"]["name"] == "Импорт ООД"
    assert imp["counts"]["invoices"] == 1
    assert imp["counts"]["invoice_lines"] == 1
    assert imp["counts"]["counterparts"] == 1
    assert imp["counts"]["products"] == 1
    assert imp["attachments"] == 1

    Companies.set_active(super.username, new_id)

    products = json_response(get(conn, "/v1/products"), 200)["items"]
    assert hd(products)["stock_quantity"] == "10.0000"

    invoices = json_response(get(conn, "/v1/invoices"), 200)["items"]
    assert hd(invoices)["number"] == "P-1"

    cps = json_response(get(conn, "/v1/counterparts"), 200)["items"]
    assert hd(cps)["name"] == "Доставчик"
  end

  test "импортът е само за superadmin (403)", %{company: company} do
    {:ok, user} = Accounts.create_user("имп@baga.example", "Имп", "парола-123")
    {:ok, role_id} = Access.role_id_by_name(Access.role_admin())
    Access.grant(user.id, company.id, role_id)
    Companies.set_active(user.username, company.id)

    conn =
      build_conn()
      |> auth_conn(user)
      |> post("/v1/companies/import-archive", %{"content_base64" => ""})

    assert json_response(conn, 403)["detail"] == "импортът на архив е за супер администратор"
  end

  defp superadmin do
    {:ok, user} =
      Accounts.create_user("root@baga.example", "Супер", "парола-123", "super_admin",
        is_super_admin: 1
      )

    user
  end
end
