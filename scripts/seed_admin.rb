#!/usr/bin/env ruby
# Seeds / upserts an admin user. Usage:
#   ruby scripts/seed_admin.rb "Full Name" email@example.com password ROLE
#
# ROLE is a roles.id or a role slug — `ruby scripts/seed_admin.rb … 5` and
# `… warehouse_manager` are equivalent. Run with no arguments to list the roles
# available. Defaults to Super Admin.
require 'bundler/setup'
Bundler.require(:default)
require './src/app'
App.load!

full_name = ARGV[0] || 'Sirisha'
email     = ARGV[1] || 'admin@himalayanfurnituremart.in'
password  = ARGV[2] || 'admin123'
role_arg  = ARGV[3] || '1'

def available_roles
  App::Models::Role.order(:id).map { |r| "  #{r.id}  #{r.slug}#{' (full access)' if r.full_access}" }.join("\n")
end

role =
  if role_arg.to_s =~ /\A\d+\z/
    App::Models::Role[role_arg.to_i]
  else
    App::Models::Role.first(slug: role_arg.to_s)
  end

if role.nil?
  puts "Unknown role: #{role_arg}. Available roles:\n#{available_roles}"
  exit 1
end

user = App::Models::User.find(email: email) || App::Models::User.new(email: email)
user.full_name = full_name
user.password  = password
user.role      = role.id
user.active    = true
if user.save
  puts "OK: #{user.email} (id=#{user.id}, role=#{role.name} [#{role.id}])"
else
  puts "FAILED: #{user.errors.inspect}"
  exit 1
end
