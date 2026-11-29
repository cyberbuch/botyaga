defmodule Botyaga.Repo.Migrations.AddEnglishFields do
  use Ecto.Migration

  def change do
    alter table(:companies) do
      add :name_en, :string, default: ""
      add :address_en, :string, default: ""
    end

    alter table(:products) do
      add :name_en, :string, default: ""
    end
  end
end
