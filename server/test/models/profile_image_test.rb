require "test_helper"

class ProfileImageTest < ActiveSupport::TestCase
  def setup
    @profiles = [ users(:curator), organizations(:test_org) ]
  end

  test "profile images are optional and accept PNG and both JPEG extensions" do
    @profiles.each do |profile|
      assert_predicate profile, :valid?

      %w[jpg jpeg png].each do |extension|
        profile.profile_image = { io: StringIO.new(image_header(extension)), filename: "avatar.#{extension}" }
        assert profile.valid?, "#{profile.class} .#{extension}: #{profile.errors.full_messages}"
      end
    end
  end

  test "profile images reject other image formats" do
    @profiles.each do |profile|
      profile.profile_image = { io: StringIO.new("GIF89a".b), filename: "avatar.gif" }
      assert_not profile.valid?
      assert profile.errors.of_kind?(:profile_image, :content_type_invalid)
    end
  end

  test "profile images must be strictly smaller than 5 MB" do
    @profiles.each do |profile|
      profile.profile_image = { io: StringIO.new(image_header("png")), filename: "avatar.png" }
      profile.profile_image.blob.byte_size = 5.megabytes - 1
      assert_predicate profile, :valid?

      profile.profile_image.blob.byte_size = 5.megabytes
      assert_not profile.valid?
      assert_includes profile.errors[:profile_image].first, "less than 5 MB"
    end
  end

  private

  def image_header(extension)
    extension == "png" ? "\x89PNG\r\n\x1A\n".b : "\xFF\xD8\xFF".b
  end
end
