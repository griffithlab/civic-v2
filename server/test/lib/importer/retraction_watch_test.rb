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

  test "a retraction wins in either order without resolving and reopening flags on reimport" do
    import(@retraction, @concern)
    assert_equal "Retraction", @source.reload.retraction_nature
    assert_equal Date.new(2023, 11, 1), @source.retraction_date.to_date
    assert_equal "Retraction reason", @source.retraction_reasons
    flag = bot_flags.sole

    import(@concern, @retraction)
    import(@concern, @retraction)
    assert_equal "Retraction", @source.reload.retraction_nature
    assert_equal flag, bot_flags.sole
    assert_equal "open", flag.reload.state
    @eid.reload.valid?
    assert_includes @eid.errors[:source_id], "Source has been marked as retracted by Retraction Watch."
  end

  test "a later reinstatement resolves the retraction even with a more recent concern" do
    reinstatement = [ "0", @source.citation_id, "Reinstatement", "12/1/2023 0:00", "Réintégration" ]
    import(@retraction)
    flag = bot_flags.sole

    rows = [ @retraction, reinstatement, @concern ]
    [ rows, rows.reverse ].each do |notices|
      import(*notices)
      assert_equal "Reinstatement", @source.reload.retraction_nature
      assert_equal "resolved", flag.reload.state
    end
    assert_equal Date.new(2023, 12, 1), @source.retraction_date.to_date
    assert_equal "Réintégration", @source.retraction_reasons
    assert_equal flag, bot_flags.sole
    @eid.reload.valid?
    assert_empty @eid.errors[:source_id]
  end

  test "a retraction wins against earlier and same-day reinstatements in either order" do
    [ "10/1/2023", "11/1/2023" ].each do |date|
      reinstatement = [ "0", @source.citation_id, "Reinstatement", date, "Reinstated" ]
      [ @retraction, reinstatement ].permutation.each do |rows|
        import(*rows)
        assert_equal "Retraction", @source.reload.retraction_nature
        assert_equal "open", bot_flags.sole.state
      end
    end
  end

  test "uses the latest notice of equal priority across both PMID columns" do
    correction = [ @source.citation_id, "0", "Correction", "12/15/2024", "Corrected" ]
    import(correction, @concern)
    assert @source.reload.retracted
    assert_equal "Correction", @source.retraction_nature
    assert_equal Date.new(2024, 12, 15), @source.retraction_date.to_date
    assert_equal "Corrected", @source.retraction_reasons
    assert_empty bot_flags
  end

  test "same-day retractions keep the same reason regardless of row order" do
    other = @retraction.dup
    other[4] = "Another reason"
    import(@retraction, other)
    reason = @source.reload.retraction_reasons
    import(other, @retraction)
    assert_equal reason, @source.reload.retraction_reasons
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

  test "an empty or malformed feed cannot clear an existing retraction" do
    import(@retraction)
    assert_raises(ArgumentError) { import }
    assert_raises(ArgumentError) { import(@unrelated, headers: HEADERS - [ "RetractionPubMedID" ]) }
    assert_raises(ArgumentError) { import([ "0", "0", "Correction", "1/1/2025", "" ]) }
    assert_raises(ArgumentError) { import([ "0", "invalid", "Correction", "1/1/2025", "" ]) }
    assert_raises(ArgumentError) { import([ "0", @source.citation_id, nil, "1/1/2025", "" ]) }
    assert_raises(ArgumentError) { import([ "0", @source.citation_id, "Correction", "invalid", "" ]) }
    assert_equal "Retraction", @source.reload.retraction_nature
    assert_equal "open", bot_flags.sole.state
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
