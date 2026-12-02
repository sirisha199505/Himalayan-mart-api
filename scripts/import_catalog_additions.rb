#!/usr/bin/env ruby
# Add the catalogue additions in scripts/data/catalog-additions.json:
#   - the "Combo Sets" category (1BHK / 2BHK packages)
#   - MBM India's BIFMA-certified chair range (from MBM's product brochure)
#   - the 1BHK and 2BHK combo-set products
#   - the client's own bed and wardrobe designs (photos in public/images/products/hfm)
#
# New products are created INACTIVE with price 0, so nothing reaches the shop
# until its price is entered and "Show on store" is switched on in the admin.
# Re-running only refreshes content fields (name, description, images, specs)
# — never price, stock or the on/off switch an admin has set.
#
#   RBENV_VERSION=3.4.1 bundle exec ruby scripts/import_catalog_additions.rb
require 'bundler/setup'
Bundler.require(:default)
require 'json'
require './src/app'
App.load!

CONTENT = %i[name category short_description description seating].freeze
JSONB   = %i[images badges specs].freeze

doc = JSON.parse(File.read(File.join(App.root, 'scripts', 'data', 'catalog-additions.json')), symbolize_names: true)

doc[:categories].each do |c|
  App::Models::Category.first(slug: c[:slug]) || App::Models::Category.create(c.merge(active: true))
end

created = updated = 0
doc[:products].each do |r|
  attrs = r.slice(*CONTENT)
  JSONB.each { |k| attrs[k] = Sequel.pg_jsonb(r[k] || []) }

  product = App::Models::Product.first(slug: r[:slug])
  if product
    product.update(attrs)
    updated += 1
  else
    App::Models::Product.create(attrs.merge(slug: r[:slug], price: 0, in_stock: true, active: false))
    created += 1
  end
end

puts "Catalogue additions: #{created} products created (hidden, price 0), #{updated} refreshed."
