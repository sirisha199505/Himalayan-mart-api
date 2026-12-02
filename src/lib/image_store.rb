require 'base64'
require 'securerandom'

# Stores admin-uploaded images in S3 instead of the database.
#
# The admin panel sends a device upload as a data: URL inside the form. Before
# a record is saved, `externalize` finds every such image (in any field, any
# depth — e.g. products.images or a finish's image), uploads it to the bucket
# under images/uploads/YYYY/MM/, and puts the public S3 URL in its place.
#
# Settings (.env): AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_REGION,
# AWS_S3_BUCKET. The bucket policy must allow public read of images/*.
module App::ImageStore
  class Error < StandardError; end

  PREFIX = 'images/uploads'.freeze
  MAX_BYTES = 10 * 1024 * 1024
  TYPES = { 'image/jpeg' => 'jpg', 'image/jpg' => 'jpg', 'image/png' => 'png',
            'image/webp' => 'webp', 'image/gif' => 'gif', 'image/avif' => 'avif' }.freeze
  DATA_URL = %r{\Adata:(image/[\w.+-]+);base64,(.+)\z}m

  module_function

  def bucket
    ENV['AWS_S3_BUCKET'].to_s.strip
  end

  def region
    ENV['AWS_REGION'].to_s.strip.then { |r| r.empty? ? 'ap-south-1' : r }
  end

  def configured?
    !bucket.empty? && !ENV['AWS_ACCESS_KEY_ID'].to_s.strip.empty? && !ENV['AWS_SECRET_ACCESS_KEY'].to_s.strip.empty?
  end

  # Returns a copy of `value` with every data:image URL replaced by its S3 URL.
  def externalize(value)
    case value
    when String then data_url?(value) ? upload(value) : value
    when Array then value.map { |v| externalize(v) }
    when Hash then value.each_with_object(value.class.new) { |(k, v), h| h[k] = externalize(v) }
    else value
    end
  end

  def data_url?(str)
    str.start_with?('data:image/')
  end

  def upload(data_url)
    raise Error, 'Image storage (S3) is not configured' unless configured?

    m = DATA_URL.match(data_url) or raise Error, 'Unreadable image upload'
    ext = TYPES[m[1].downcase] or raise Error, "Unsupported image type #{m[1]} (use JPG, PNG, WebP, GIF or AVIF)"
    bytes = Base64.decode64(m[2])
    raise Error, 'Image is larger than 10 MB' if bytes.bytesize > MAX_BYTES

    key = "#{PREFIX}/#{Time.now.utc.strftime('%Y/%m')}/#{SecureRandom.uuid}.#{ext}"
    client.put_object(bucket: bucket, key: key, body: bytes, content_type: m[1].downcase,
                      cache_control: 'public, max-age=31536000, immutable')
    "https://#{bucket}.s3.#{region}.amazonaws.com/#{key}"
  rescue Aws::Errors::ServiceError, Seahorse::Client::NetworkingError => e
    App.logger.error("S3 upload failed: #{e.class}: #{e.message}")
    raise Error, 'Could not upload the image to storage, please try again'
  end

  def client
    @client ||= Aws::S3::Client.new(region: region)
  end
end
