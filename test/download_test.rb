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
