# frozen_string_literal: true

require_relative "./rest_request.rb"
require "json"

class GroupsIO
  # Raised when a listing fails part way; items holds what was listed before that
  class ListingError < StandardError
    attr_reader :items

    def initialize(message, items)
      super(message)
      @items = items
    end
  end

  def initialize(username, password, base_url: "https://groups.io/api/")
    @base_url = base_url
    login(username, password)
  end

  def login(username, password)
    route = "v1/login"
    parameter_array = []
    parameter_array << ["email", username]
    parameter_array << ["password", password]
    parameter_array << %w[api_key nonce]

    # credentials go in the body, because URLs tend to end up in server logs
    url = @base_url + route
    request = RestRequest.new(content_type: "application/x-www-form-urlencoded")
    response = request.http_post(url, body: URI.encode_www_form(parameter_array))
    unless response.code == "200"
      # only report the error type: the rest of the body might echo what was sent
      type = response.body.to_s[/"type"\s*:\s*"(\w+)"/, 1]
      raise "Authentication failed.\n\tCode:\t#{response.code}\n\tError:\t#{type || "unknown"}"
    end

    all_cookies = response.get_fields("set-cookie")
    cookies_array = []
    all_cookies.each do |cookie|
      cookies_array.push(cookie.split("; ")[0])
    end
    @cookies = cookies_array.join("; ")

    @user_object = JSON.parse(response.body)["user"]
  end

  def user
    @user_object
  end

  def subscriptions
    @user_object["subscriptions"]
  end

  def get_albums(group_id)
    parameter_array = []
    parameter_array << ["group_id", group_id]

    list_all("v1/getalbums?" + URI.encode_www_form(parameter_array))
  end

  def get_photos(group_id, album_id)
    parameter_array = []
    parameter_array << ["group_id", group_id]
    parameter_array << ["album_id", album_id]

    list_all("v1/getphotos?" + URI.encode_www_form(parameter_array))
  end

  private

  # follows next_page_token until every page has been read
  def list_all(route)
    items = []
    url = @base_url + route

    loop do
      response = RestRequest.new(cookies: @cookies).http_get(url)
      raise "HTTP #{response.code} #{response.message}" unless response.code == "200"

      body = JSON.parse(response.body)
      raise "Unexpected reply from the API" unless body["data"].is_a?(Array)

      items += body["data"]
      break unless body["has_more"]

      url = @base_url + route + "&page_token=#{body["next_page_token"]}"
    end

    items
  rescue JSON::ParserError
    raise ListingError.new("Unreadable reply from the API", items)
  rescue StandardError => e
    raise ListingError.new(e.message, items)
  end
end
