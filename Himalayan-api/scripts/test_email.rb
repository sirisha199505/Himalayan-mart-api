#!/usr/bin/env ruby
# Sends one test email through the configured SMTP provider, so credentials can
# be checked without placing a real order. Usage:
#   ruby scripts/test_email.rb you@example.com
#
# Reads SMTP_* and EMAIL_FROM from .env (or the real environment on Render).
require 'bundler/setup'
Bundler.require(:default)

env_file = File.expand_path('../.env', __dir__)
if File.exist?(env_file)
  File.foreach(env_file) do |line|
    line = line.strip
    next if line.empty? || line.start_with?('#')
    key, _, value = line.partition('=')
    key = key.strip
    ENV[key] ||= value.strip.gsub(/\A["']|["']\z/, '') unless key.empty?
  end
end

require './src/app'
App.load!

to = ARGV[0].to_s.strip
if to.empty?
  abort "Usage: ruby scripts/test_email.rb you@example.com"
end

puts "configured?  #{App::Mailer.configured?}"
puts "host:port    #{App::Mailer.host}:#{App::Mailer.port}"
puts "username     #{App::Mailer.username.empty? ? '(none)' : App::Mailer.username}"
puts "from         #{App::Mailer.from_address}"
puts "helo domain  #{App::Mailer.helo_domain}"
puts "sending to   #{to}"
puts '-' * 50

ok = App::Mailer.deliver(
  to: to,
  subject: 'Himalayan Mart — SMTP test',
  html: <<-HTML
    <html><body style="font-family:Arial,Helvetica,sans-serif;color:#1c2b2e;">
      <h2 style="color:#2e6e6a;">SMTP is working</h2>
      <p>If you are reading this, order receipts and password reset emails
         will reach customers.</p>
    </body></html>
  HTML
)

puts ok ? 'RESULT: sent — check the inbox (and the spam folder)' : 'RESULT: FAILED — see the error above'
exit(ok ? 0 : 1)
