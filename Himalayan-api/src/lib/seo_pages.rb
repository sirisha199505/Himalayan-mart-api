# The pages whose search-result title and description can be edited from
# Admin → SEO Management.
#
# Only fixed pages are listed. Product *detail* pages already derive their title and description from the record
# itself (see generateMetadata in the product [slug] page), so an override here would
# just be a second place to keep in sync.
#
# `path` is the join key: the storefront asks for its own path, so a row only
# takes effect if its path matches a real route. That's why it's a fixed list
# and not free text — "Shop" was a row nobody could ever match.
module App
  module Seo
    PAGES = [
      { path: '/',              label: 'Home',         group: 'Main' },
      { path: '/products',      label: 'Shop / Products', group: 'Main' },
      { path: '/faq',           label: 'FAQ',          group: 'Content' },
      { path: '/contact',       label: 'Contact',      group: 'Main' }
    ].freeze

    PATHS = PAGES.map { |p| p[:path] }.freeze

    def self.page_for(path)
      PAGES.find { |p| p[:path] == path.to_s }
    end

    def self.valid_path?(path)
      PATHS.include?(path.to_s)
    end

    def self.label_for(path)
      page_for(path)&.dig(:label)
    end

    # Old free-text `page` values, so the rows already saved keep working
    # instead of silently detaching when paths become the key.
    LEGACY_LABELS = {
      'home' => '/', 'homepage' => '/', 'shop' => '/products',
      'products' => '/products', 'faq' => '/faq', 'faqs' => '/faq',
      'contact' => '/contact'
    }.freeze

    def self.path_from_legacy(label)
      LEGACY_LABELS[label.to_s.strip.downcase]
    end

    def self.catalog
      PAGES.map { |p| { path: p[:path], label: p[:label], group: p[:group] } }
    end
  end
end
