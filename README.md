# Himalayan Furniture — API

The backend for the Himalayan Furniture store. It serves the shop (products,
cart checkout, customer accounts) and the admin panel (orders, inventory,
users). Built with Ruby, [Roda](https://roda.jeremyevans.net) and
[Sequel](https://sequel.jeremyevans.net) on a PostgreSQL database.

The website itself lives in the separate **hf-ui** repo.

## Folder guide

```
config.ru            Starts the app (entry point for the web server)
Rakefile             Commands such as `rake db:migrate`
Dockerfile           How the app is built for hosting (Render)
RBAC.md              How admin roles and permissions work

src/
  app.rb             App setup: database connection, loads everything below
  routes.rb          Every URL the API answers, and which service handles it
  services/          The business logic — one file per area
                       (products.rb, orders.rb, checkout.rb, users.rb, …)
                       base.rb holds the shared list/create/update/delete code
  models/            One file per database table (product.rb → products table)
  migrations/        Numbered database changes, applied in order (0001 … 0014)
  helpers/           Login / current-user checks used by the routes
  lib/               Shared tools: email sending, permissions list,
                       customer login, SEO pages, small plugins
```

**How a request flows:** URL → `src/routes.rb` → a file in `src/services/`
→ a table via `src/models/` → JSON back to the website.

## Running it locally

1. Install Ruby **3.4.1** and run `bundle install`.
2. Create a `.env` file in this folder (never commit it) with:

   | Setting | What it is |
   |---|---|
   | `DB_URL` | PostgreSQL connection string |
   | `JWT_SECRET` | Secret used to sign login tokens |
   | `RACK_ENV` | `development` locally, `production` when hosted |
   | `POOL_SIZE` | Number of database connections |
   | `EMAIL_FROM` | Sender address for order emails |
   | `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET` | Payment gateway keys |
   | `PAYMENT_TEST_MODE` | `true` to use Razorpay test payments |
   | `STOREFRONT_URL` | Website address, used in email links |
   | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | Amazon S3 access keys |
   | `AWS_REGION` | S3 region (default `ap-south-1`) |
   | `AWS_S3_BUCKET` | S3 bucket name |

   Images uploaded in the admin panel are stored in this bucket under
   `images/uploads/YYYY/MM/` (see `src/lib/image_store.rb`); the database keeps
   only their links. The bucket must allow public read of `images/*`.

3. Load the settings into your terminal: `set -a; source .env; set +a`
4. Update the database: `rake db:migrate`
5. Start the API: `bundle exec puma -p 9292` (runs on http://localhost:9292)

Staff logins are added in the admin panel under **User Management**.

## Changing the database

Add a new numbered file in `src/migrations/` (e.g. `0015_add_something.rb`),
then run `rake db:migrate` **on every database before deploying the code** —
the API stops on start-up if the code expects tables the database doesn't have.
