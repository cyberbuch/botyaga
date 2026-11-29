defmodule BotyagaWeb.CompanySecretsTest do
  use BotyagaWeb.ConnCase, async: false

  alias Botyaga.{Accounts, Addr, Companies}

  setup do
    {:ok, user} =
      Accounts.create_user("sec@baga.example", "Сек", "парола-123", "super_admin",
        is_super_admin: 1
      )

    {:ok, company, _} =
      Companies.create(%{"name" => "Сек ООД", "eik" => "207123456"}, user)

    Companies.set_active(user.username, company.id)
    conn = auth_conn(build_conn(), user)

    settings =
      Jason.encode!(%{"mistral_api_key" => "sk-secret-123", "zhipu_api_key" => "zhipu-456"})

    json_response(patch(conn, "/v1/companies/#{company.id}", %{"settings" => settings}), 200)

    {:ok, conn: conn, company: company}
  end

  test "settings маскира AI ключовете в отговора, но ги пази за AI", %{
    conn: conn,
    company: company
  } do
    body = json_response(get(conn, "/v1/companies/#{company.id}"), 200)
    settings = Jason.decode!(body["settings"])
    assert settings["mistral_api_key"] == "••••••••"
    assert settings["zhipu_api_key"] == "••••••••"
    refute body["settings"] =~ "sk-secret-123"
    assert Addr.mistral_key(company.id) == "sk-secret-123"
  end

  test "запис с маска запазва ключа; нова стойност го сменя", %{conn: conn, company: company} do
    masked = Jason.encode!(%{"mistral_api_key" => "••••••••", "zhipu_api_key" => "••••••••"})
    json_response(patch(conn, "/v1/companies/#{company.id}", %{"settings" => masked}), 200)
    assert Addr.mistral_key(company.id) == "sk-secret-123"

    new = Jason.encode!(%{"mistral_api_key" => "sk-new-789"})
    json_response(patch(conn, "/v1/companies/#{company.id}", %{"settings" => new}), 200)
    assert Addr.mistral_key(company.id) == "sk-new-789"
  end
end
