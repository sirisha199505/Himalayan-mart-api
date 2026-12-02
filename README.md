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

scripts/             One-off tools, run by hand (not part of the live app)
  serve.sh           Run the API locally
  seed_admin.rb      Create or update an admin login
  seed_store.rb      Fill an empty database with starter data
  import_*.rb        Load products / categories / FAQs from scripts/data/
  data/              JSON files exported from the website for importing
  preview_order_emails.rb   Save the order emails as HTML to check their look
  test_email.rb      Send a test email
  tasks.rb           Generator for new model files

.github/workflows/   keep-warm job: pings the API so the free host doesn't sleep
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

3. Update the database: `bundle exec rake db:migrate`
4. Start the API: `scripts/serve.sh` (runs on http://localhost:9292)

Create an admin login with
`bundle exec ruby scripts/seed_admin.rb "Full Name" email@example.com password`.

## Changing the database

Add a new numbered file in `src/migrations/` (e.g. `0015_add_something.rb`),
then run `rake db:migrate` **on every database before deploying the code** —
the API stops on start-up if the code expects tables the database doesn't have.
