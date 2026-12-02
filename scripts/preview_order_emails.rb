#!/usr/bin/env ruby
# Renders the two order emails to HTML files so the wording and layout can be
# reviewed in a browser — no SMTP account, no real order. Usage:
#   ruby scripts/preview_order_emails.rb [output_dir]
require 'bundler/setup'
Bundler.require(:default)
require './src/app'
App.load!

out_dir = ARGV[0] || '.'

# A stand-in order with the shape the templates read. Not saved anywhere.
Sample = Struct.new(
  :code, :customer, :email, :phone, :address, :city, :state, :pincode,
  :line_items, :total, :payment_method, :payment_status, :currency, :date,
  keyword_init: true
)

order = Sample.new(
  code: 'HFM-1042',
  customer: 'Ananya Reddy',
  email: 'ananya@example.com',
  phone: '+91 98765 43210',
  address: 'Flat 402, Lake View Apartments, Banjara Hills',
  city: 'Hyderabad', state: 'Telangana', pincode: '500034',
  line_items: [
    { 'slug' => 'himalaya-3-seater-sofa', 'name' => 'Himalaya 3-Seater Sofa', 'price' => 54_990, 'qty' => 1 },
    { 'slug' => 'aria-4-seater-dining-set', 'name' => 'Aria 4-Seater Dining Set', 'price' => 42_990, 'qty' => 2 }
  ],
  total: 140_970,
  payment_method: 'cod',
  payment_status: 'cod_pending',
  currency: 'INR',
  date: Time.now.strftime('%Y-%m-%d')
)

svc = App::Services::Checkout.allocate

{
  'order-email-customer.html' => [:customer_email_html, "Your Himalayan Mart order #{order.code}"],
  'order-email-owner.html'    => [:owner_email_html,    "New order #{order.code} — #{order.customer}"]
}.each do |file, (method, subject)|
  html = svc.send(method, order)
  path = File.join(out_dir, file)
  File.write(path, "<!-- Subject: #{subject} -->\n#{html}")
  puts "#{path}"
  puts "   subject: #{subject}"
end

puts "\nOpen the files in a browser to review wording and layout."
