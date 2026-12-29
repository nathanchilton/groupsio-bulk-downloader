# frozen_string_literal: true

require_relative "test_helper"
require "json"

class LoginTest < DownloaderTest
  PASSWORD = "s3cret &+=pass"
  ENCODED = URI.encode_www_form_component(PASSWORD)

  def login
    GroupsIO.new("me@example.com", PASSWORD, base_url: @server.url("/api/"))
  end

  def test_password_is_sent_in_the_body_not_the_url
    serve("/api/v1/login", '{"user":{"subscriptions":[]}}', headers: { "Set-Cookie" => "a=b; Path=/" })
    login

    request = @server.requests.fetch(0)
    assert_equal "POST", request[:verb]
    assert_equal "/api/v1/login", request[:target]
    assert_equal "application/x-www-form-urlencoded", request[:headers]["content-type"]
    form = URI.decode_www_form(request[:body]).to_h
    assert_equal({ "email" => "me@example.com", "password" => PASSWORD, "api_key" => "nonce" }, form)
  end

  def test_failed_login_does_not_repeat_the_password
    body = JSON.generate("type" => "bad_password", "echo" => [PASSWORD, ENCODED])
    serve("/api/v1/login", body, status: "400 Bad Request")

    error = assert_raises(RuntimeError) { login }
    assert_includes error.message, "400"
    assert_includes error.message, "bad_password"
    refute_includes error.message, PASSWORD
    refute_includes error.message, ENCODED
  end
end
