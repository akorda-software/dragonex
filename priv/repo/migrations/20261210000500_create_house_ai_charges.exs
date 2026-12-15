defmodule Dragonex.Repo.Migrations.CreateHouseAiCharges do
  use Ecto.Migration

  def change do
    # Keep daily usage attributable even when its table is deleted.
    create table(:house_ai_charges, primary_key: false) do
      add(:id, :text, primary_key: true)
      add(:game_id, :bigint, null: false)
      add(:user_id, :bigint)
      add(:day, :date, null: false)
      add(:amount, :bigint, null: false)
      add(:settled, :boolean, null: false, default: false)
    end

    create(index(:house_ai_charges, [:game_id]))
    create(index(:house_ai_charges, [:user_id, :day]))
  end
end
