# frozen_string_literal: true

require_relative "test_helper"
require "json"

class ResumeTest < DownloaderTest
  JPEG = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xFF\xD9".b

  FakeGio = Struct.new(:photos) do
    def get_albums(_group_id)
      [{ "id" => 7, "title" => "Album" }]
    end

    def get_photos(_group_id, _album_id)
      photos
    end
  end

  def photo(id, name, body, **options)
    { "id" => id, "name" => name, "download_url" => serve("/#{id}", body, **options) }
  end

  def run_download(*photos)
    problems = []
    quietly { problems = download_group(FakeGio.new(photos), "group_id" => 1, "group_name" => "club") }
    problems
  end

  def album
    Dir.glob("club/Album/*").map { |path| File.basename(path) }.sort
  end

  def read(name)
    File.binread("club/Album/#{name}")
  end

  def existing(name, body)
    FileUtils.mkdir_p "club/Album"
    File.binwrite("club/Album/#{name}", body)
  end

  def manifest
    JSON.parse(read(".gio-manifest.json"))
  end

  def test_second_run_downloads_nothing
    photos = [photo(1, "Picnic", JPEG + "one"), photo(2, "Picnic", JPEG + "two"), photo(3, "Lake.png", "three")]
    run_download(*photos)
    @server.requests.clear

    assert_empty run_download(*photos)
    assert_empty @server.requests
    assert_equal ["Lake.PNG", "Picnic-2.JPG", "Picnic.JPG"], album
    assert_equal({ "1" => "Picnic.JPG", "2" => "Picnic-2.JPG", "3" => "Lake.PNG" }, manifest)
  end

  def test_cut_off_download_is_fetched_again_next_run
    good = photo(1, "a.jpg", "data")
    assert_equal 1, run_download(good, photo(2, "b.jpg", "half", length: 8)).size
    assert_equal ["a.JPG"], album
    @server.requests.clear

    assert_empty run_download(good, photo(2, "b.jpg", "complete"))
    assert_equal ["/2"], @server.requests.map { |request| request[:target] }
    assert_equal "complete", read("b.JPG")
  end

  def test_interrupting_leaves_no_file_that_looks_finished
    URI::HTTP.class_eval do
      alias_method :real_open, :open
      define_method(:open) { |*| raise Interrupt }
    end
    assert_raises(Interrupt) { run_download(photo(1, "a.jpg", "data")) }
    assert_empty Dir.glob("club/**/*", File::FNM_DOTMATCH).select { |path| File.file?(path) }
  ensure
    URI::HTTP.class_eval do
      alias_method :open, :real_open
      remove_method :real_open
    end
  end

  def test_files_from_an_earlier_version_are_recognised
    existing "Picnic.JPG", JPEG + "two"
    existing "Lake.PNG", "three"
    # the old script overwrote the first "Picnic" with the second
    photos = [photo(1, "Picnic", JPEG + "number one"), photo(2, "Picnic", JPEG + "two"), photo(3, "Lake.png", "three")]

    assert_empty run_download(*photos)
    assert_equal ["Lake.PNG", "Picnic-2.JPG", "Picnic.JPG"], album
    assert_equal JPEG + "two", read("Picnic.JPG")
    assert_equal JPEG + "number one", read("Picnic-2.JPG")
    assert_equal({ "1" => "Picnic-2.JPG", "2" => "Picnic.JPG", "3" => "Lake.PNG" }, manifest)
  end

  def test_an_incomplete_earlier_file_is_kept_and_the_photo_fetched_again
    existing "a.JPG", "ha"

    run_download(photo(1, "a.jpg", "half and half"))

    assert_equal ["a-2.JPG", "a.JPG"], album
    assert_equal "half and half", read("a-2.JPG")
  end

  def test_without_a_length_earlier_files_are_compared_by_content
    existing "same.JPG", "data"
    existing "other.JPG", "da"

    run_download(photo(1, "same.jpg", "data", length: nil), photo(2, "other.jpg", "data", length: nil))

    assert_equal ["other-2.JPG", "other.JPG", "same.JPG"], album
  end

  def test_a_deleted_file_is_fetched_again_under_the_same_name
    photos = [photo(1, "a.jpg", "one"), photo(2, "a.jpg", "two")]
    run_download(*photos)
    File.delete("club/Album/a.JPG")

    run_download(*photos)

    assert_equal ["a-2.JPG", "a.JPG"], album
    assert_equal "one", read("a.JPG")
  end

  def test_accented_titles_resume
    existing "Café ñ.JPG", "data"
    photos = [photo(1, "Café ñ.jpg", "data")]

    2.times { assert_empty run_download(*photos) }

    assert_equal 1, album.size
  end

  def test_jpeg_files_from_an_earlier_version_are_recognised
    existing "a.JPEG", "data"

    assert_empty run_download(photo(1, "a.JPEG", "data"))

    assert_equal ["a.JPEG"], album
    assert_equal({ "1" => "a.JPEG" }, manifest)
  end

  def test_a_new_photo_taking_a_deleted_files_name_does_not_hide_the_old_one
    first = photo(1, "a.jpg", "one")
    run_download(first)
    File.delete("club/Album/a.JPG")

    run_download(photo(2, "a.jpg", "two"), first)

    assert_equal ["a-2.JPG", "a.JPG"], album
    assert_equal "two", read("a.JPG")
    assert_equal "one", read("a-2.JPG")
    assert_equal({ "1" => "a-2.JPG", "2" => "a.JPG" }, manifest)
  end

  def test_a_damaged_manifest_is_rebuilt
    photos = [photo(1, "a.jpg", "one")]
    run_download(*photos)
    File.write("club/Album/.gio-manifest.json", "{oops")

    assert_empty run_download(*photos)
    assert_equal ["a.JPG"], album
    assert_equal({ "1" => "a.JPG" }, manifest)
  end

  def test_unusable_photo_titles_get_a_name_from_the_id
    run_download(photo(1, "..", "one"), photo(2, "!", "two"), photo(3, ".gio-manifest.json", "three"))

    assert_equal ["photo-1.PLAIN", "photo-2.PLAIN", "photo-3"], album
    assert_equal "photo-3", manifest["3"]
  end
end
