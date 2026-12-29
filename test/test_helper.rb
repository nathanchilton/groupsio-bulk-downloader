# frozen_string_literal: true

require "minitest/autorun"
require "socket"
require "tmpdir"
require_relative "../batch_download_groups.io.rb"

# A tiny local HTTP server. Routes map a path to a lambda returning the raw response.
class FakeServer
  attr_reader :requests, :routes

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @routes = {}
    @requests = []
    @thread = Thread.new do
      loop { handle(@server.accept) }
    end
  end

  def url(path)
    "http://127.0.0.1:#{@server.addr[1]}#{path}"
  end

  def stop
    @thread.kill
    @thread.join
    @server.close
  end

  private

  def handle(socket)
    verb, target, = socket.gets.to_s.split
    return unless target

    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.split(":", 2)
      headers[name.downcase] = value.strip
    end
    body = socket.read(headers["content-length"].to_i)
    @requests << { verb: verb, target: target, headers: headers, body: body }
    route = @routes[target.split("?").first]
    socket.write(route ? route.call(@requests.last) : FakeServer.response("", status: "404 Not Found"))
  rescue SystemCallError, IOError
    # the client hung up early
  rescue StandardError => e
    # a broken route must not stop the server, which would leave the test waiting
    warn "FakeServer: #{e.class}: #{e.message}"
  ensure
    socket.close
  end

  def self.response(body, status: "200 OK", length: body.bytesize, headers: {})
    head = "HTTP/1.1 #{status}\r\nConnection: close\r\n"
    head += "Content-Length: #{length}\r\n" if length
    headers.each { |name, value| head += "#{name}: #{value}\r\n" }
    "#{head}\r\n".b + body.b
  end
end

class DownloaderTest < Minitest::Test
  def setup
    @server = FakeServer.new
    @tmp = Dir.mktmpdir
    @previous = Dir.pwd
    Dir.chdir @tmp
  end

  def teardown
    Dir.chdir @previous
    FileUtils.remove_entry @tmp
    @server.stop
  end

  def serve(path, body, **options)
    @server.routes[path] = ->(_) { FakeServer.response(body, **options) }
    @server.url(path)
  end

  def files
    Dir.glob("**/*").select { |path| File.file?(path) }.sort
  end

  def quietly
    result = nil
    capture_io { result = yield }
    result
  end
end
