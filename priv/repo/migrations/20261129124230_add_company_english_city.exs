defmodule Botyaga.Repo.Migrations.AddCompanyEnglishCity do
  use Ecto.Migration

  def change do
    alter table(:companies) do
      add :city_en, :string, default: ""
      add :post_code_en, :string, default: ""
    end
  end
end
