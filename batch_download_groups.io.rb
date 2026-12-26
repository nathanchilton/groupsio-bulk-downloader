# frozen_string_literal: true

require "open-uri"
require "fileutils"
require "json"
require_relative "./groups_io.rb"

FIX_MISSING_FILENAMES = true
REPLACE_JPEG_WITH_JPG = true
CAPITIALIZE_FILE_EXTENSIONS = true
# Downloads are written here first, then renamed once their final name is known
PARTIAL_DOWNLOAD = ".gio-download.part"
# Records, in each album directory, which file holds which photo ID
MANIFEST = ".gio-manifest.json"

class Manifest
  def initialize(path = MANIFEST)
    @path = path
    @files = load
  end

  def file_for(id)
    @files[id.to_s]
  end

  # true if this file is already recorded as holding some photo
  def claimed?(filename)
    @files.values.any? { |other| File.exist?(other) && File.identical?(other, filename) }
  end

  def record(id, filename)
    # a file holds one photo: forget any removed photo that used to have this name
    @files.delete_if { |_, other| File.exist?(other) && File.identical?(other, filename) }
    @files[id.to_s] = filename
    File.write("#{@path}.part", JSON.pretty_generate(@files))
    File.rename("#{@path}.part", @path)
  end

  private

  def load
    return {} unless File.exist?(@path)

    # only plain names in this directory are trusted
    JSON.parse(File.read(@path, encoding: Encoding::UTF_8)).to_h.select { |_, name| name.is_a?(String) && File.basename(name) == name }
  rescue JSON::ParserError, TypeError, NoMethodError
    puts "\tCould not read #{@path}, starting a new one"
    {}
  end
end

def normalize_file_extension(extension)
  extension = ".jpg" if extension.downcase == ".jpeg" && REPLACE_JPEG_WITH_JPG
  extension = extension.upcase if CAPITIALIZE_FILE_EXTENSIONS
  extension
end

def sanitize_filename(filename)
  extension = File.extname(filename)

  # If the "extension" includes things like spaces or parenthesis, then it really isn't an extension, is it?
  if /[ \(\)]+/.match?(extension)
    extension = ""
  end

  basename = filename.sub(extension, "")
  extension = normalize_file_extension(extension)

  # replace + or & with "and"
  sanitized_version = basename.gsub(/\s*[\+&]\s*/, " and ")
  sanitized_version = sanitized_version.gsub("%", "percent")

  # Remove exclamation points
  sanitized_version.delete!("!")

  # Replace fancy apostrophes with standard ones
  sanitized_version.tr!("’", "'")

  # Forward slashes (or backslashes) can't be allowed in a file name
  sanitized_version.tr!("/", "-")
  sanitized_version.tr!('\\', "-")

  # replace with whitespace: ? \ / : ; | [ ] { } < > , " !
  sanitized_version.gsub!(%r{[?\\/:;\|\[\]\{\}<>,’"]}, " ")
  sanitized_version.strip!

  # replace blocks of whitespace with a single space
  sanitized_version.gsub!(/\s+/, " ")

  unless extension.downcase.match? /\.(jpe?g|png|gif|bmp)/
    unless extension.empty?
      puts "\nUnknown extension, keeping the name as it is:
Filename:\t#{sanitized_version}
Extension:\t'#{extension}'\n"
    end
  end

  sanitized_version + extension
end

# Group and album titles become a single directory name. Titles that were already
# safe are kept as they are, so that earlier downloads still match.
def safe_directory_name(title)
  name = title.to_s.delete("\0").tr("/", "-")
  name = name.tr(File::ALT_SEPARATOR, "-") if File::ALT_SEPARATOR
  ["", ".", ".."].include?(name) ? "untitled" : name
end

def numbered_filename(filename, index)
  extension = File.extname(filename)
  basename = filename.sub(extension, "")
  "#{basename}-#{index}#{extension}"
end

def ensure_unique_filename(filename)
  if File.exist?(filename)
    puts "\tFile already exists: #{filename}"
    original = filename
    index = 2

    filename = numbered_filename(original, index)
    while File.exist?(filename)
      index += 1
      filename = numbered_filename(original, index)
    end

    puts "\tGenerated unique filename: #{filename}\n"
  end

  filename
end

# Files in this directory which could be an earlier download of a photo with this
# (sanitized) name: the name itself or a numbered copy, plus any detected extension
def earlier_downloads(filename, manifest)
  names = [filename]
  if File.extname(filename).empty?
    names += %w[.jpg .png .gif .bmp .webp .tiff .heic].map { |ext| filename + normalize_file_extension(ext) }
  end

  # earlier versions kept ".JPEG" when the title did not spell it in lower case
  names += names.grep(/\.jpg\z/i).map { |name| name.sub(/\.jpg\z/i, ".JPEG") } if REPLACE_JPEG_WITH_JPG

  patterns = names.map do |name|
    extension = File.extname(name)
    /\A#{Regexp.escape(name.sub(extension, ""))}(?:-(\d+))?#{Regexp.escape(extension)}\z/
  end

  # read names as UTF-8 whatever the locale says
  matches = Dir.children(".", encoding: Encoding::UTF_8).select(&:valid_encoding?).map do |child|
    match = patterns.lazy.map { |pattern| pattern.match(child) }.find(&:itself)
    [match[1].to_i, child] if match && File.file?(child) && !manifest.claimed?(child)
  end

  matches.compact.sort.map(&:last)
end

# Asks how big a download is without reading it, or nil if the server does not say
def remote_size(href)
  uri = URI(href.to_s)
  return unless uri.is_a?(URI::HTTP)

  catch(:size) do
    uri.open("Accept-Encoding" => "identity", :content_length_proc => ->(length) { throw :size, length })
    nil
  end
end

# Downloads href in full to path, raising if the transfer fails or is cut short
def save_download(href, path)
  uri = URI(href.to_s)
  raise "Not a web address" unless uri.is_a?(URI::HTTP)

  # ask for the bytes unencoded, so that Content-Length can be checked
  uri.open("Accept-Encoding" => "identity") do |image|
    encoding = image.content_encoding
    raise "Unexpected content encoding: #{encoding.join(", ")}" unless (encoding - ["identity"]).empty?

    written = File.open(path, "wb") { |file| IO.copy_stream(image, file) }
    expected = image.meta["content-length"]
    if expected && !image.meta["transfer-encoding"] && written != expected.to_i
      raise "Incomplete download: got #{written} of #{expected} bytes"
    end
  end
end

def download_file(href, filename, problems = [], id: nil, manifest: nil)
  title = filename
  manifest = nil if id.nil?
  recorded = manifest&.file_for(id)
  if recorded && File.file?(recorded)
    puts "\t\tAlready downloaded: #{recorded}"
    return
  end
  extension = File.extname(filename)

  if extension.downcase == ".part"
    puts "\t\tSkipping partial file: #{filename}"
  else

    # If the "extension" includes things like spaces or parenthesis, then it really isn't an extension, is it?
    if /[ \(\)]+/.match?(extension)
      extension = ""
    end

    filename = sanitize_filename(filename)
    filename = "photo-#{id || "unknown"}" if ["", ".", ".."].include?(filename) || filename.casecmp?(MANIFEST)

    # Before the manifest existed, files could only be told apart by name and size
    candidates = manifest ? earlier_downloads(filename, manifest) : []
    size = remote_size(href) unless candidates.empty?
    if size && (found = candidates.find { |name| File.size(name) == size })
      puts "\t\tAlready downloaded: #{found}"
      manifest.record(id, found)
      return
    end

    save_download(href, PARTIAL_DOWNLOAD)

    # if the server gave no size, the contents have to be compared instead
    if (found = candidates.find { |name| FileUtils.identical?(name, PARTIAL_DOWNLOAD) })
      puts "\t\tAlready downloaded: #{found}"
      manifest.record(id, found)
      return
    end

    if extension.empty? && FIX_MISSING_FILENAMES

      begin
        # Use the file command to determine the mimetype
        # Use a capital "I" on macOS and a lowercase "i" on Linux
        # Windows users should probably set FIX_MISSING_FILENAMES to false
        arguments = /darwin/.match?(RUBY_PLATFORM) ? "-Ib" : "-ib"
        extension = "." + IO.popen(["file", arguments, PARTIAL_DOWNLOAD], &:read).delete("\n").match(%r{/(\w+);})[1]
        puts "\t\tExtension from mimetype:\t#{extension}"
        extension = normalize_file_extension(extension)
        puts "\t\tNot a known image type: #{extension}" unless extension.downcase.match?(/\.(jpe?g|png|gif|bmp)/)

        filename += extension
      rescue => e
        problems << "#{title}: saved without a file extension (#{e.message})"
        puts "\t\t#{problems.last}"
        extension = ""
      end
    end

    # only now is the final name known, so this is where clashes have to be checked
    # a file recorded for this photo but since removed gets its old name back
    filename = recorded && !File.exist?(recorded) ? recorded : ensure_unique_filename(filename)
    File.rename(PARTIAL_DOWNLOAD, filename)
    manifest&.record(id, filename)
  end
ensure
  File.delete(PARTIAL_DOWNLOAD) if File.exist?(PARTIAL_DOWNLOAD)
end

# Returns a description of everything that could not be downloaded
def download_group(gio, group)
  problems = []
  group_id = group["group_id"]
  group_directory = safe_directory_name(group["group_name"])
  FileUtils.mkdir_p group_directory

  # the block form of chdir always restores the previous directory
  Dir.chdir group_directory do
    list_items("Album list", problems) { gio.get_albums(group_id) }.each do |album|
      puts "\nDownloading photos for album: #{album["title"]}"
      download_album(gio, group_id, album, problems)
    end
  end

  problems
end

# Runs a listing call, falling back to whatever was listed before it failed
def list_items(label, problems)
  yield
rescue GroupsIO::ListingError => e
  problems << "#{label}: #{e.message}"
  puts "\t#{problems.last}"
  e.items
end

def download_album(gio, group_id, album, problems)
  # create directory for album
  directory = safe_directory_name(album["title"])
  FileUtils.mkdir_p directory

  Dir.chdir directory do
    # get a list of photos for that album
    photos = list_items("Album #{album["title"]}", problems) { gio.get_photos(group_id, album["id"]) }

    manifest = Manifest.new

    # download each of the photos
    photos.each do |photo|
      puts "\t#{photo["name"]}"
      begin
        download_file(photo["download_url"], photo["name"].to_s, problems, id: photo["id"], manifest: manifest)
      rescue StandardError => e
        problems << "#{album["title"]} / #{photo["name"]}: #{e.message}"
        puts "\t\tFailed: #{e.message}"
      end
    end
  end
rescue StandardError => e
  problems << "Album #{album["title"]}: #{e.message}"
  puts "\t#{problems.last}"
end

def main
  require "dotenv/load"

  gio_username = ENV["GIO_USERNAME"]
  gio_password = ENV["GIO_PASSWORD"]

  gio = GroupsIO.new(gio_username, gio_password)
  group = {}

  case ARGV[0]
  when "list"
    puts "ID\tName"
    puts "-----\t----"
    puts gio.subscriptions.map {|subscription| "#{subscription['group_id']}\t#{subscription['group_name']}"}.join("\n")
    exit(0)
  when /^\d+$/
    group = gio.subscriptions.find { |subscription| subscription["group_id"] == ARGV[0].to_i }
  when /\w+/
    group = gio.subscriptions.find { |subscription| subscription["group_name"] == ARGV[0] }
  else
    puts "Usage: 
Username and password are supplied by adding them to a .env file.

To install necessary Ruby gems: (these commands may need to be run with sudo)
  $ gem install bundler
  $ bundle install

To list available subscribed groups:
  $ bundle exec ruby batch_download_groups.io.rb list 

To download all photos for a group, specify the group ID number or the name:
  $ bundle exec ruby batch_download_groups.io.rb 12345   
  $ bundle exec ruby batch_download_groups.io.rb w6ek    

"
    exit(0)
  end

  unless group
    puts "Group not found in subscription list: #{ARGV[0]}"
    exit(-1)
  end

  problems = download_group(gio, group)
  return if problems.empty?

  puts "\n#{problems.size} problem(s):"
  problems.each { |problem| puts "  #{problem}" }
  exit(1)
end

main if $PROGRAM_NAME == __FILE__
