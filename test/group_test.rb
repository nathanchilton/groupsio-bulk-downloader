# frozen_string_literal: true

require_relative "test_helper"

class GroupTest < DownloaderTest
  FakeGio = Struct.new(:albums, :photos) do
    def get_albums(_group_id)
      albums.each_with_index.map { |title, id| { "id" => id, "title" => title } }
    end

    def get_photos(_group_id, album_id)
      [{ "id" => album_id + 100, "name" => "p#{album_id}.jpg", "download_url" => photos }]
    end
  end

  def download(*titles, group_name: "club")
    gio = FakeGio.new(titles, serve("/p", "data"))
    Dir.mkdir "out"
    Dir.chdir("out") do
      quietly { download_group(gio, "group_id" => 1, "group_name" => group_name) }
    end
  end

  def photos
    Dir.glob("**/*.JPG", File::FNM_DOTMATCH).sort
  end

  def test_slash_in_a_title_does_not_nest_directories
    download("Field Day 6/22", "Later")

    assert_equal ["out/club/Field Day 6-22/p0.JPG", "out/club/Later/p1.JPG"], photos
  end

  def test_titles_cannot_escape_the_download_folder
    download("../../escaped", "#{@tmp}/absolute", "..", ".", "", "~", group_name: "..")

    assert_equal 6, photos.size
    assert photos.all? { |path| path.start_with?("out/untitled/") }, photos.inspect
    assert_equal ["out"], Dir.children(@tmp)
  end

  def test_safe_titles_are_left_alone
    titles = ["Bob's (2019) Party!", "6.22 Field day", "Q&A: what?", "~misc", ".hidden"]
    download(*titles)

    titles.each_with_index { |title, i| assert File.file?("out/club/#{title}/p#{i}.JPG"), title }
  end
end
