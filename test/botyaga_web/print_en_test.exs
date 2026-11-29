defmodule BotyagaWeb.PrintEnTest do
  use BotyagaWeb.ConnCase, async: false

  alias Botyaga.{Accounts, Companies}
  alias Botyaga.Printing
  alias Botyaga.Printing.{Invoice, Load}

  setup do
    {:ok, user} =
      Accounts.create_user("printen@baga.example", "Печат", "парола-123", "super_admin",
        is_super_admin: 1
      )

    {:ok, company, _} =
      Companies.create(
        %{
          "name" => "Демо ООД",
          "name_en" => "Demo Ltd",
          "address_en" => "1 Example Street",
          "city" => "София",
          "city_en" => "Sofia",
          "post_code" => "1000",
          "mol" => "Иван Петров",
          "mol_en" => "Ivan Petrov",
          "eik" => "207123456"
        },
        user
      )

    Companies.set_active(user.username, company.id)
    conn = auth_conn(build_conn(), user)
    accounts = json_response(get(conn, "/v1/accounts?limit=500"), 200)["items"]
    bn = Map.new(accounts, &{&1["number"], &1["id"]})

    cp =
      json_response(
        post(conn, "/v1/counterparts", %{"name" => "Foreign Client", "country" => "DE"}),
        201
      )

    prod =
      json_response(
        post(conn, "/v1/products", %{
          "name" => "Стока",
          "name_en" => "Goods",
          "product_type" => "30",
          "is_inventory" => true,
          "inventory_account_id" => bn["304"],
          "revenue_account_id" => bn["702"]
        }),
        201
      )

    inv =
      json_response(
        post(conn, "/v1/invoices", %{
          "direction" => "out",
          "number" => "S-1",
          "issue_date" => "2026-01-15",
          "counterpart_id" => cp["id"],
          "lines" => [
            %{
              "product_id" => prod["id"],
              "description" => "Стока",
              "quantity" => "2",
              "unit_price" => "100.00",
              "vat_rate" => "20",
              "net_amount" => "200.00",
              "vat_amount" => "40.00",
              "total_amount" => "240.00"
            }
          ]
        }),
        201
      )

    post(conn, "/v1/invoices/#{inv["id"]}/post", %{})
    {:ok, conn: conn, company: company, inv: inv}
  end

  test "английски печат: етикети, държава, EN име/адрес и продукт", %{company: company, inv: inv} do
    {:ok, doc} = Load.load(company.id, inv["id"])
    html = Printing.html(Invoice.blocks(doc, false, "en"))

    assert html =~ "INVOICE"
    assert html =~ "SUPPLIER"
    assert html =~ "CLIENT"
    assert html =~ "Country: Bulgaria"
    assert html =~ "Country: Germany"
    assert html =~ "Demo Ltd"
    assert html =~ "1 Example Street"
    assert html =~ "Sofia"
    assert html =~ "MOL: Ivan Petrov"
    assert html =~ "Prepared by: Ivan Petrov"
    refute html =~ "Иван Петров"
    assert html =~ "Goods"
    assert html =~ "TOTAL DUE"
    assert html =~ "In words:"
    assert html =~ "two hundred and forty euro"
  end

  test "българският печат остава с държава България", %{company: company, inv: inv} do
    {:ok, doc} = Load.load(company.id, inv["id"])
    html = Printing.html(Invoice.blocks(doc, false, "bg"))

    assert html =~ "ФАКТУРА"
    assert html =~ "ДОСТАВЧИК"
    assert html =~ "Държава: България"
    assert html =~ "Демо ООД"
    assert html =~ "МОЛ: Иван Петров"
    assert html =~ "Съставил: Иван Петров"
    refute html =~ "Ivan Petrov"
  end

  test "превод без API ключ → 422", %{conn: conn} do
    conn = post(conn, "/v1/products/translate", %{"text" => "Стока"})
    assert json_response(conn, 422)["detail"] =~ "Mistral API ключ"
  end

  test "превод на празен текст → 422", %{conn: conn} do
    conn = post(conn, "/v1/products/translate", %{"text" => ""})
    assert json_response(conn, 422)["detail"] == "текстът е празен"
  end

  test "английски ODT за редактиране (LibreOffice)", %{company: company, inv: inv} do
    {:ok, r} = Invoice.build(company.id, inv["id"], "odt", false, "en")
    assert r.format == "odt"
    assert byte_size(r.bytes) > 0
  end
end
