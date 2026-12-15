defmodule Dragonex.Repo.Migrations.CreateAiMeasurements do
  use Ecto.Migration

  def change do
    create table(:ai_measurements) do
      add(:game_id, references(:games, on_delete: :delete_all), null: false)
      add(:run_id, :text, null: false)
      add(:role, :text, null: false)
      add(:event, :text, null: false)
      add(:data, :map, null: false)
    end

    create(index(:ai_measurements, [:game_id]))
  end
end
