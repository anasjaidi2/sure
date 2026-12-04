class CreateZakatAssessmentRevisions < ActiveRecord::Migration[8.1]
  def change
    create_table :zakat_assessment_revisions do |t|
      t.references :user, type: :uuid, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :assessment_key, null: false
      t.string :snapshot_revision, null: false
      t.decimal :amount, null: false
      t.datetime :created_at, null: false
    end

    add_index :zakat_assessment_revisions, [ :user_id, :assessment_key, :snapshot_revision ],
      unique: true, name: "index_zakat_revisions_on_assessment_and_snapshot"
    add_index :zakat_assessment_revisions, [ :user_id, :assessment_key, :id ],
      name: "index_zakat_revisions_on_assessment_and_order"
  end
end
