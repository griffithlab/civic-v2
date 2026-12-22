require "test_helper"
require "csv"
require "tempfile"

class RetractionWatchTest < ActiveSupport::TestCase
  HEADERS = %w[RetractionPubMedID OriginalPaperPubMedID RetractionNature RetractionDate Reason]

  def setup
    @bot = User.create!(id: Constants::CIVICBOT_USER_ID, username: "civicbot", role: :curator)
    @source = sources(:pubmed_source)
    @eid = evidence_items(:submitted_ei)
    @retraction = [ "0", @source.citation_id, "Retraction", "11/1/2023 12:00:00 AM", "Retraction reason" ]
    @concern = [ "0", @source.citation_id, "Expression of Concern", "2/2/2024", "Concern reason" ]
    @unrelated = [ "0", "991002", "Correction", "1/1/2025", "Other paper" ]
  end

  test "a downgrade resolves only the bot retraction flag and requests reevaluation once for rejected evidence" do
    @eid.update!(status: "rejected")
    import(@retraction)
    retraction_flag = bot_flags.sole
    curator_flag = flags(:open_flag)
    curator_flag.open_activity.update!(note: retraction_flag.open_activity.note)
    other_flag = Activities::FlagEntity.new(flagging_user: @bot, flaggable: @eid, note: "Other issue").perform.flag

    import(@concern)
    import(@concern)
    assert_equal "Expression of Concern", @source.reload.retraction_nature
    assert_equal "resolved", retraction_flag.reload.state
    assert_equal "open", curator_flag.reload.state
    assert_equal "open", other_flag.reload.state
    reevaluation = bot_flags.where(state: "open").where.not(id: other_flag.id).sole
    assert_match(/Re-evaluate EID/, reevaluation.open_activity.note)
    assert_empty bot_flags(evidence_items(:accepted_ei)).where(state: "open")
  end

  test "removing a retraction clears its metadata and resolves the flag" do
    import(@retraction)
    flag = bot_flags.sole
    import(@unrelated)
    assert_not @source.reload.retracted
    assert_nil @source.retraction_nature
    assert_nil @source.retraction_date
    assert_nil @source.retraction_reasons
    assert_equal "resolved", flag.reload.state
  end

  test "removing a non-retraction does not request reevaluation" do
    @eid.update!(status: "rejected")
    import(@concern)
    import(@unrelated)
    assert_not @source.reload.retracted
    assert_empty bot_flags
  end

  test "a failed flag resolution rolls back both removed sources and updates" do
    # Ensure find_each writes the other source before reaching the failing resolution.
    other = Source.create!(id: @source.id - 1, citation_id: @unrelated[1], source_type: "PubMed")
    import(@retraction)
    failing_resolution = Class.new(Activities::ResolveFlag) do
      def after_actions
        raise "Resolution failed"
      end
    end

    stub_const(Activities, :ResolveFlag, failing_resolution) do
      error = assert_raises(RuntimeError) { import(@unrelated) }
      assert_match(/Resolution failed/, error.message)
    end
    assert_not other.reload.retracted
    assert_equal "Retraction", @source.reload.retraction_nature
    assert_equal "open", bot_flags.sole.state
  end

  private
  def bot_flags(eid = @eid)
    eid.flags.where(flagging_user: @bot)
  end

  def import(*rows, headers: HEADERS)
    Tempfile.create([ "retraction_watch", ".csv" ]) do |file|
      file.write(CSV.generate_line(headers))
      rows.each { |row| file.write(CSV.generate_line(row)) }
      file.flush
      Importer::RetractionWatch.new(file).import
    end
  end
end
