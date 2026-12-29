# frozen_string_literal: true

require_relative "test_helper"
require "json"

class ProblemsTest < DownloaderTest
  def photo(id, name, url)
    { "id" => id, "name" => name, "download_url" => url }
  end

  def page(data, next_token = nil)
    JSON.generate("data" => data, "has_more" => !next_token.nil?, "next_page_token" => next_token)
  end

  # serves one album holding the given getphotos pages
  def gio_with(*pages)
    serve("/api/v1/login", '{"user":{"subscriptions":[]}}', headers: { "Set-Cookie" => "a=b" })
    serve("/api/v1/getalbums", page([{ "id" => 7, "title" => "Album" }]))
    @server.routes["/api/v1/getphotos"] = lambda do |_|
      body, options = pages.shift
      FakeServer.response(body, **(options || {}))
    end
    GroupsIO.new("me@example.com", "pw", base_url: @server.url("/api/"))
  end

  def run_download(gio)
    problems = []
    quietly { problems = download_group(gio, "group_id" => 1, "group_name" => "club") }
    problems
  end

  def test_failed_and_cut_off_downloads_are_skipped_and_reported
    gio = gio_with([page([
      photo(1, "missing.jpg", @server.url("/nope")),
      photo(2, "short.jpg", serve("/short", "half", length: 100)),
      photo(3, "chunked.jpg", serve("/cut", "64\r\nhalf", length: nil, headers: { "Transfer-Encoding" => "chunked" })),
      photo(4, "no-url.jpg", nil),
      photo(5, "good.jpg", serve("/good", "data"))
    ])])

    problems = run_download(gio)

    assert_equal ["club/Album/good.JPG"], files.grep(/jpg/i)
    assert_empty Dir.glob("**/*.part", File::FNM_DOTMATCH)
    assert_equal 4, problems.size, problems.inspect
    ["missing.jpg", "short.jpg", "chunked.jpg", "no-url.jpg"].each do |name|
      assert problems.any? { |problem| problem.include?(name) }, name
    end
  end

  def test_a_bad_api_page_keeps_the_photos_already_listed
    first = [photo(1, "good.jpg", serve("/good", "data"))]
    gio = gio_with([page(first, 2)], ['{"object":"error"}', { status: "500 Oops" }])

    problems = run_download(gio)

    assert_equal ["club/Album/good.JPG"], files.grep(/jpg/i)
    assert_equal 1, problems.size, problems.inspect
  end

  def test_unrecognised_content_keeps_the_file
    quietly { download_file(serve("/html", "<html><body>hi</body></html>"), "Mystery") }
    quietly { download_file(serve("/x", "data"), "Field day 6.22") }

    assert_equal ["Field day 6.22", "Mystery.HTML"], files
  end
end
