require 'uri'

# This app has no dotenv gem, so `rake db:migrate` used to abort with "DB_URL
# environment variable is required" unless you remembered `set -a; source .env;
# set +a` first. Load .env here instead — but never override a variable that is
# already set, so a host injecting its own config (Render) still wins. Must run
# BEFORE requiring src/app, which reads ENV at load time (POOL_SIZE).
def load_dotenv(path)
  return unless File.exist?(path)
  File.foreach(path) do |line|
    line = line.strip
    next if line.empty? || line.start_with?('#')
    key, sep, value = line.partition('=') # first '=' only: values like
    next if sep.empty?                    # ?sslmode=require survive intact
    ENV[key.strip] ||= value.strip.sub(/\A(["'])(.*)\1\z/m, '\2')
  end
end
load_dotenv(File.expand_path('.env', __dir__))

require './src/app'

namespace :db do
  desc "Run migrations"
  task :migrate, [:version] do |t, args|
    require "sequel/core"
    Sequel.extension :migration
    version = args[:version].to_i if args[:version]

    # Name the target host (never the credentials — this used to `puts` the whole
    # connection string, password included, into every log that ran the task).
    host = begin
      URI.parse(App.db_url).host
    rescue StandardError
      'the configured database'
    end
    puts "Migrating #{host}#{version ? " to version #{version}" : ''}…"

    Sequel.connect(App.db_url) do |db|
      db.extension :pg_enum
      before = current_schema_version(db)
      Sequel::Migrator.run(db, "src/migrations", target: version)
      after = current_schema_version(db)
      puts before == after ?
        "Already at version #{after} — nothing to apply." :
        "Done: version #{before.inspect} -> #{after}."
    end
  end
end

# This app uses the integer migrator, so the version lives in schema_info.version
# (absent on a database that has never been migrated).
def current_schema_version(db)
  db[:schema_info].get(:version)
rescue StandardError
  nil
end


require 'optparse'


namespace :create do
  desc "Creates Model"
  task :models do
    models = []
    OptionParser.new do |opts|
      opts.banner = "Usage: rake create:models [options]"
      opts.on("-n", "--names ARG", String) { |str| models += str.split(',') }
    end.parse!
    puts models
    exit
  end
end

# Usage: rake db:migrate            (DB_URL is read from .env, or the real env)
# Rollback to a version: rake db:migrate[4]   — 0 unwinds everything
# Override the target DB: DB_URL="postgres://…" rake db:migrate