# frozen_string_literal: true

require_relative "test_helper"

class DownloadTest < DownloaderTest
  def test_downloads_a_photo_from_a_url
    quietly { download_file(serve("/a", "JPEGDATA"), "Picnic.jpg") }

    assert_equal ["Picnic.JPG"], files
    assert_equal "JPEGDATA", File.binread("Picnic.JPG")
  end

  def test_follows_redirects
    target = serve("/real", "JPEGDATA")
    url = serve("/moved", "", status: "302 Found", headers: { "Location" => target })
    quietly { download_file(url, "Picnic.jpg") }

    assert_equal "JPEGDATA", File.binread("Picnic.JPG")
  end

  def test_never_runs_a_command_from_the_server
    quietly do
      begin
        download_file("|touch pwned", "Picnic.jpg")
      rescue StandardError
        nil
      end
    end
    sleep 0.2

    refute File.exist?("pwned")
  end
end

class DuplicateNameTest < DownloaderTest
  JPEG = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xFF\xD9".b

  def test_photos_without_an_extension_do_not_overwrite_each_other
    quietly do
      download_file(serve("/a", JPEG + "one"), "Picnic")
      download_file(serve("/b", JPEG + "two"), "Picnic")
    end

    assert_equal ["Picnic-2.JPG", "Picnic.JPG"], files
    assert_equal JPEG + "one", File.binread("Picnic.JPG")
    assert_equal JPEG + "two", File.binread("Picnic-2.JPG")
  end
end
