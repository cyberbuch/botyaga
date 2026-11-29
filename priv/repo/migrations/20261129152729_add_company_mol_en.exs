defmodule Botyaga.Repo.Migrations.AddCompanyMolEn do
  use Ecto.Migration

  def change do
    alter table(:companies) do
      add :mol_en, :string, default: ""
    end
  end
end
