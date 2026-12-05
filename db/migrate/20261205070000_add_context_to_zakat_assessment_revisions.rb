class AddContextToZakatAssessmentRevisions < ActiveRecord::Migration[8.1]
  def change
    add_column :zakat_assessment_revisions, :assessment_context, :jsonb
  end
end
