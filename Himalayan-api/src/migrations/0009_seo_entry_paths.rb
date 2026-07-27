# Make SEO entries addressable by the page they control.
#
# `seo_entries.page` was free text ("Home", "Shop", "Gallery"), so nothing could
# reliably match a row to a route — "Shop" isn't a route on this site at all.
# `path` is the real join key: the storefront asks for its own path and gets the
# row back, or nothing. `page` stays as the human label shown in the admin list.
#
# og_image lets a page override the default social-share card, which is the
# other half of "how this page looks when it's shared or listed".
Sequel.migration do
  up do
    alter_table(:seo_entries) do
      add_column :path, String
      add_column :og_image, String, text: true
    end

    # Reconnect the rows that already exist. Postgres allows several NULLs under
    # a unique index, so anything unrecognised simply stays unmatched (and
    # therefore inert) rather than blocking the migration.
    legacy = {
      'home' => '/', 'homepage' => '/', 'shop' => '/products',
      'products' => '/products', 'gallery' => '/gallery',
      'collections' => '/collections', 'blog' => '/blog',
      'stories' => '/stories', 'faq' => '/faq', 'faqs' => '/faq',
      'contact' => '/contact', 'case studies' => '/case-studies',
      'case-studies' => '/case-studies'
    }

    taken = []
    self[:seo_entries].order(:id).each do |row|
      path = legacy[row[:page].to_s.strip.downcase]
      next if path.nil? || taken.include?(path)

      taken << path
      self[:seo_entries].where(id: row[:id]).update(path: path)
    end

    # One entry per page — two rows claiming /gallery would make which one wins
    # a matter of insertion order.
    add_index :seo_entries, :path, unique: true, name: :seo_entries_path_uidx
  end

  down do
    alter_table(:seo_entries) do
      drop_index :path, name: :seo_entries_path_uidx
      drop_column :og_image
      drop_column :path
    end
  end
end
