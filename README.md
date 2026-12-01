# HydroServer GCP Deployment Template

This repository is a template for deploying [**HydroServer**](https://www.hydroserver.org) to
[**Google Cloud Platform**](https://cloud.google.com) (GCP). It contains GitHub Actions workflows that use
[**Terraform**](https://developer.hashicorp.com/terraform) infrastructure-as-code (IaC) to provision, update, and tear
down HydroServer deployments. The guide below walks you through creating your own copy of this repository, setting up
a new deployment, managing existing deployments, and tearing deployments down.

---

## About This Template

This repository is an example that organizations can copy as a starting point for their own HydroServer deployments.
Once you create a repository from it, that repository is yours: you choose its settings, maintain it, and decide which
later changes from this template to adopt, if any.

- **No migration guarantees.** This template may change at any time, including replacing GCP services or renaming
  resources and variables. If you bring later changes from this template into your repository, review the Terraform
  plan carefully before applying it. We don't document or script migrations beyond what Terraform does on its own, and
  some changes may replace or remove resources.
- **HydroServer upgrades are separate.** Deploying a new HydroServer release by changing **HYDROSERVER_VERSION** is a
  normal part of using this template, and the workflows run HydroServer's database migrations for you. See
  [Update a HydroServer Deployment](#update-a-hydroserver-deployment).
- **Adjust it to fit your organization.** The defaults favor a small, low-cost deployment. Review the configuration,
  IAM role, and network settings against your organization's own requirements before deploying to production.

### Architecture

Each deployment runs HydroServer's web service on **Cloud Run**, and its Celery worker and Celery scheduler on Cloud Run
worker pools, with a **Cloud SQL for PostgreSQL** database, a **Memorystore for Redis** cache and task queue, and
**Cloud Storage** buckets for static and media files. The Celery worker, Celery scheduler, and Memorystore are optional
(see **CELERY_ENABLED**). A global **external Application Load Balancer** serves HydroServer at your domain: it sends
`/static/*` and `/media/*` to the buckets through **Cloud CDN** and everything else to the web service. **Cloud Armor**
filters and rate limits requests before they reach the web service. Management commands (`migrate`, `collectstatic`,
and admin account creation) run as a one-off **Cloud Run job**.

![HydroServer GCP architecture](doc/architecture.png)

### Prerequisites

- A **GCP project** that will host HydroServer, and permission to enable APIs, create custom IAM roles, service
  accounts, workload identity pools, Cloud Storage buckets, and SSL certificates in it.
- A **GitHub organization or account** where you can create a repository with GitHub Actions and
  [environments](https://docs.github.com/en/actions/deployment/targeting-different-environments/using-environments-for-deployment)
  enabled.
- A **domain or subdomain** for HydroServer, with access to its DNS records.
- The [**Google Cloud CLI**](https://cloud.google.com/sdk/docs/install) (`gcloud`) for the one-time project setup.

Terraform doesn't need to be installed locally to deploy. The workflows install a pinned version.

---

## Provision a HydroServer Deployment

### Create Your Repository

1. On this repository's GitHub page, select **Use this template** → **Create a new repository**, and create the new
   repository in your organization. A private repository is recommended.
2. Replace the example values used throughout this guide (such as `hydroserver.example.org`) with your own as you go.

Each GitHub environment in your repository is one HydroServer deployment (e.g., `dev`, `stage`, `prod`).

### GitHub Environment Setup

1. In your repository, create a new environment with a short, unique name (e.g., `dev`, `stage`, `prod`). Names must
   start with a lowercase letter and contain only lowercase letters, digits, and dashes, up to 12 characters, because
   they're used in GCP resource names.
   - Under **Deployment branches and tags**, choose *Selected branches and tags* and add the branches deployments run
     from (e.g., `main`). GCP only grants workflow access to jobs running in an environment.
   - Add the environment name to the workload identity provider's attribute condition (see *Google Cloud Project
     Setup*, *Step 6*). Workflows can't authenticate to GCP from an environment that isn't listed there.
2. Create the following variables in the GitHub environment:

   - **PROXY_BASE_URL**  
     The base URL HydroServer will be served from, including the HTTP scheme.  
     *Example*: `https://hydroserver.example.org`

   - **HYDROSERVER_VERSION**  
     The tag of the HydroServer release you want to deploy. See https://github.com/hydroserver2/hydroserver/releases.
     This variable is required, and `latest` isn't allowed. To deploy a new release, change this value and rerun the
     *Apply HydroServer Deployment* workflow. This template only deploys HydroServer v2 releases.  
     *Example*: `v2.0.0`

     *WARNING*: Don't deploy prerelease builds (e.g., `v2.0.0b7`) to production instances. These builds are meant to
     be used for dev and test instances and may break Django's database migration history.

   - **PUBLIC_ACCESS_ENABLED**  
     Controls whether the Cloud Run web service and the static and media buckets are publicly readable. This should be
     set to `false` during initial set up. After the services are created, GCP project administrators should resolve
     anything that would block public access to them (see
     [HydroServer Terraform Apply Workflow](#hydroserver-terraform-apply-workflow)). Then change this value to `true`
     and rerun the *Apply HydroServer Deployment* workflow. The web service only accepts traffic through the load
     balancer, so HydroServer is reachable at `PROXY_BASE_URL` but not at its Cloud Run `run.app` URL.

   - **PREVENT_DATA_DELETION**  
     Controls whether the *Teardown HydroServer Deployment* workflow can be run, and prevents deletion of the Cloud SQL
     instance and media bucket. This can be set to `false` for testing or development deployments, but should always
     be set to `true` for production instances.

   - **PREVENT_SERVICE_DELETION**  
     Turns on deletion protection for the Cloud Run web service, worker pools, and job, and prevents deletion of a
     static bucket that still has files in it. Set this to `false` before running the *Teardown HydroServer
     Deployment* workflow.  
     *Default*: `true`

3. Create the following secret in the GitHub environment:

   - **SMTP_URL**  
     The URL of the mail server HydroServer uses to send account emails, such as password resets and verification
     emails. Also set **AUTO_EMAIL** (see [HydroServer Configuration Settings](#hydroserver-configuration-settings)) to
     an address this mail server is allowed to send from.

### Google Cloud Project Setup

1. Choose the **GCP project** that will host HydroServer. Each project can host multiple deployments if environment
   names are unique. Every resource Terraform creates is named `hs-<environment>` (or contains it), and resources that
   support labels are labeled `hydroserver-environment`. The project must have the Google-managed `default` VPC
   network, which Memorystore and the Serverless VPC connector use.
2. Enable the APIs HydroServer and the workflows use:
   ```
   gcloud services enable --project=<project-id> \
     iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com cloudresourcemanager.googleapis.com \
     compute.googleapis.com run.googleapis.com sqladmin.googleapis.com redis.googleapis.com \
     vpcaccess.googleapis.com artifactregistry.googleapis.com secretmanager.googleapis.com \
     monitoring.googleapis.com logging.googleapis.com storage.googleapis.com
   ```
3. Create a private **Cloud Storage bucket** to store Terraform state, in the region HydroServer will be deployed in.
   The bucket name must be globally unique.
   ```
   gcloud storage buckets create gs://<bucket-name> --project=<project-id> --location=<region> \
     --uniform-bucket-level-access --public-access-prevention
   ```
   - Add a lifecycle rule that deletes saved Terraform plans (stored under `plans/`) after 14 days. Save the following
     as `lifecycle.json`:
     ```json
     {"rule": [
       {"action": {"type": "Delete"}, "condition": {"age": 14, "matchesPrefix": ["plans/"]}},
       {"action": {"type": "Delete"}, "condition": {"isLive": false, "daysSinceNoncurrentTime": 1, "matchesPrefix": ["plans/"]}}
     ]}
     ```
     Then run `gcloud storage buckets update gs://<bucket-name> --versioning --lifecycle-file=lifecycle.json`.
     Versioning lets earlier state versions be restored if a deployment needs to be rolled back. The lifecycle file
     replaces any lifecycle rules already on the bucket, so check for existing rules first with
     `gcloud storage buckets describe gs://<bucket-name> --format="default(lifecycle_config)"` and merge them in.
4. Create a classic **Google-managed SSL certificate** for the domain/subdomain HydroServer will use:
   ```
   gcloud compute ssl-certificates create hydroserver-<environment> --project=<project-id> \
     --domains=hydroserver.example.org --global
   ```
   Google only finishes provisioning the certificate once the domain's DNS points to the load balancer, which happens
   after the first deployment. Until then, the certificate shows as `PROVISIONING`, which doesn't block the deployment.
5. Create a **custom IAM role** for Terraform to provision and manage GCP services. From the root of your repository:
   ```
   gcloud iam roles create hydroserverTerraform --project=<project-id> \
     --file=iam/terraform-deployer-role.yaml
   ```
   See [Required IAM Permissions](#required-iam-permissions-for-the-terraform-service-account) for what the role
   allows.
6. Create a **workload identity pool** and **provider** to connect GitHub Actions to the project. List every GitHub
   environment that deploys to this project in the attribute condition, and replace `<org>/<repo>` with your
   repository:
   ```
   gcloud iam workload-identity-pools create hydroserver-github --project=<project-id> --location=global \
     --display-name="HydroServer GitHub Actions"
   gcloud iam workload-identity-pools providers create-oidc github --project=<project-id> --location=global \
     --workload-identity-pool=hydroserver-github \
     --issuer-uri="https://token.actions.githubusercontent.com" \
     --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.environment=assertion.environment" \
     --attribute-condition="assertion.repository == '<org>/<repo>' && assertion.environment in ['dev', 'stage', 'prod']"
   ```
   The repository and environment names must match GitHub's token exactly, including case. To add an environment
   later, update the condition with `gcloud iam workload-identity-pools providers update-oidc` and the same
   `--attribute-condition` flag.
7. Create a **service account** for provisioning GCP services, grant it the role from *Step 5*, and allow GitHub
   Actions in your repository to impersonate it. `<project-number>` is the numeric project number, shown by
   `gcloud projects describe <project-id> --format="value(projectNumber)"`.
   ```
   gcloud iam service-accounts create hydroserver-terraform --project=<project-id> \
     --display-name="HydroServer Terraform"
   gcloud projects add-iam-policy-binding <project-id> \
     --member="serviceAccount:hydroserver-terraform@<project-id>.iam.gserviceaccount.com" \
     --role="projects/<project-id>/roles/hydroserverTerraform"
   gcloud iam service-accounts add-iam-policy-binding \
     hydroserver-terraform@<project-id>.iam.gserviceaccount.com --project=<project-id> \
     --role="roles/iam.workloadIdentityUser" \
     --member="principalSet://iam.googleapis.com/projects/<project-number>/locations/global/workloadIdentityPools/hydroserver-github/attribute.repository/<org>/<repo>"
   ```
8. In the GitHub environment for the deployment, create the following additional variables.

   - **GCP_PROJECT_ID**  
     The ID of the project from *Step 1*.  
     *Example*: `my-hydroserver-project`

   - **GCP_REGION**  
     The GCP region HydroServer will be deployed in. Choose a region physically near where most HydroServer users will
     be located if possible. Not all services are available in all regions. See
     https://cloud.google.com/compute/docs/regions-zones.  
     *Example*: `us-central1`

   - **TERRAFORM_BUCKET**  
     The name of the Cloud Storage bucket you created in *Step 3*. This bucket will store the Terraform state generated
     by the GitHub Actions workflows in this repository. To avoid untracked GCP resources, never delete or modify this
     bucket or its contents unless all HydroServer deployments within the project have been fully decommissioned using
     the *Teardown HydroServer Deployment* workflow.

   - **GCP_SSL_CERTIFICATE_NAME**  
     The name of the certificate you created in *Step 4*.  
     *Example*: `hydroserver-prod`

   - **GCP_IDENTITY_PROVIDER**  
     The resource name of the workload identity provider you created in *Step 6*. Don't include
     `https://iam.googleapis.com/`.  
     *Example*: `projects/123456789012/locations/global/workloadIdentityPools/hydroserver-github/providers/github`

   - **GCP_SERVICE_ACCOUNT**  
     The email of the service account you created in *Step 7*. Terraform will use this service account to provision
     necessary HydroServer resources in GCP.  
     *Example*: `hydroserver-terraform@my-hydroserver-project.iam.gserviceaccount.com`

   - **VPC_CONNECTOR_IP_RANGE**  
     An unused `/28` IP range in the project's `default` network for this environment's Serverless VPC connector, which
     Cloud Run uses to reach Memorystore. Each environment in the same project needs a different range. Only used when
     **CELERY_ENABLED** is `True`.  
     *Example*: `10.8.0.16/28`  
     *Default*: `10.8.0.0/28`

### HydroServer Configuration Settings

The following optional variables in your GitHub environment configure HydroServer and the services it runs on.

#### Application

- **DEBUG_ENABLED**  
  Enables Django debug features. This should only be set to `True` for development instances, and `False` for testing
  and production instances.  
  *Default*: `False`

- **LOG_FORMAT**  
  The format HydroServer emits application logs in.  
  *Default*: `json`

- **ALLOWED_HOSTS**  
  A comma-separated list of host/domain names HydroServer is allowed to serve.  
  *Example*: `hydroserver.example.org,hydroserver-stage.example.org`  
  *Default*: `` (empty)

- **CSRF_TRUSTED_ORIGINS**  
  A comma-separated list of trusted origins, including the HTTP scheme, that are allowed to authenticate with
  HydroServer's APIs, such as a separately hosted web app.  
  *Example*: `https://app.example.org`  
  *Default*: `` (empty)

- **NOINDEX_ENABLED**  
  Tells search engines not to index HydroServer when set to `True`.  
  *Default*: `False`

- **SESSION_COOKIE_NAME**  
  The name of HydroServer's session cookie.  
  *Default*: `hs_session`

- **SERVICE_ACCOUNT_EMAIL_DOMAIN**  
  The email domain used for HydroServer's auto-generated service account emails.  
  *Default*: `hydroserver.local`

- **AUTO_EMAIL**  
  The email address HydroServer sends account management emails from, such as password reset and verification
  emails. Set this for any deployment that sends email, and make sure the mail server in the **SMTP_URL** secret is
  allowed to send from it. The default isn't a deliverable address.  
  *Example*: `no-reply@hydroserver.example.org`  
  *Default*: `no-reply@127.0.0.1:1025`

- **ACCOUNT_SIGNUP_ENABLED**  
  Allows anyone to register accounts on HydroServer when set to `True`. If set to `False`, all regular user accounts
  will need to be created by HydroServer administrators.  
  *Default*: `True`

- **ACCOUNT_OWNERSHIP_ENABLED**  
  Allows new users to immediately create and own workspaces upon account creation when set to `True`. If set to
  `False`, HydroServer administrators will need to upgrade user accounts to allow workspace creation or ownership.  
  *Default*: `True`

- **SOCIALACCOUNT_SIGNUP_ONLY**  
  Restricts user sign-up to third-party identity providers (e.g., Google) when set to `True`.  
  *Default*: `False`

- **IDP_OIDC_ENABLED**  
  Enables HydroServer's OIDC identity provider feature when set to `True`. The RSA private key HydroServer uses to
  sign OIDC tokens is generated automatically by Terraform and stored in Secret Manager.  
  *Default*: `False`

- **MEDIA_STORAGE_ENABLED**  
  Enables media file storage in HydroServer when set to `True`.  
  *Default*: `True`

- **API_RATE_LIMITS**  
  Limits how many API requests a client can make, as a JSON object with an `anonymous` rate (per client) and an
  `authenticated` rate (per user). Rates are `<count>/<period>`, where the period is `s`, `m`, `h` or `d`. Leave out a
  key to not limit that kind of client, or set the whole value to `false` to turn API rate limiting off. These limits
  apply on top of **CLOUD_ARMOR_RATE_LIMIT**, so raise `authenticated` if data loaders post more often.  
  *Default*: `{"anonymous": "300/m", "authenticated": "1000/m"}`

- **ACCOUNT_RATE_LIMITS**  
  Limits sign-in, signup, password reset and verification email attempts, as a JSON object of
  [django-allauth rate limits](https://docs.allauth.org/en/latest/account/rate_limits.html). `{}` uses allauth's
  defaults, and any keys you set override them (e.g. `{"login_failed": "5/m/ip"}`). Set to `false` to turn account
  rate limiting off.  
  *Default*: `{}`

#### Database

- **CLOUD_SQL_TIER**  
  The machine tier used for HydroServer's Cloud SQL instance, which sets its vCPUs and memory. See
  https://cloud.google.com/sql/pricing for additional details.  
  *Default*: `db-f1-micro`

- **CLOUD_SQL_EDITION**  
  The Cloud SQL edition, which determines the available tiers: `ENTERPRISE` or `ENTERPRISE_PLUS`. See
  https://cloud.google.com/sql/docs/editions-intro for additional details.  
  *Default*: `ENTERPRISE`

- **CLOUD_SQL_DATABASE_VERSION**  
  The PostgreSQL version installed on HydroServer's Cloud SQL instance. HydroServer requires the use of PostgreSQL,
  but this variable can be used to periodically update the version of PostgreSQL used by HydroServer.  
  *Default*: `POSTGRES_17`

- **CLOUD_SQL_DISK_SIZE**  
  The disk size allocated to HydroServer's Cloud SQL instance, in gigabytes. The minimum is `10`.  
  *Default*: `10`

- **CLOUD_SQL_BACKUP_ENABLED**  
  Enables daily backups for the Cloud SQL instance when set to `true`. This variable must be set to `true` to enable
  staging data from this environment to another environment (such as staging production data to a testing instance).  
  *Default*: `true`

- **CLOUD_SQL_BACKUP_COUNT**  
  The number of daily backups Cloud SQL will retain if backups are enabled.  
  *Default*: `14`

#### Web Service

- **GUNICORN_WORKERS**  
  The number of Gunicorn web workers per web service container. This should be adjusted based on the number of vCPUs
  allocated to each web service container using the formula: `(2 x $vcpu_cores) + 1`.  
  *Default*: `3`

- **GUNICORN_THREADS**  
  The number of threads each Gunicorn worker uses, so each web container handles workers × threads requests at once
  (12 by default). Cloud Run sends each container at most that many requests, and starts another container, up to
  **CLOUD_RUN_SCALING_MAX_INSTANCE**, when they're all busy. Each thread can hold its own database connection, so keep
  `CLOUD_RUN_SCALING_MAX_INSTANCE × workers × threads`, plus the Celery worker concurrency, under the Cloud SQL tier's
  connection limit (25 for `db-f1-micro`, 50 for `db-g1-small`).  
  *Default*: `4`

- **CLOUD_RUN_WEB_CPU**  
  The number of vCPUs assigned to each web service container.  
  *Default*: `1`

- **CLOUD_RUN_WEB_MEMORY**  
  The amount of memory assigned to each web service container. Cloud Run requires at least `512Mi` per vCPU and
  allows at most `4Gi` per vCPU.  
  *Default*: `2Gi`

- **CLOUD_RUN_SCALING_MIN_INSTANCE**  
  The minimum number of web service containers Cloud Run will maintain.  
  *Default*: `1`

- **CLOUD_RUN_SCALING_MAX_INSTANCE**  
  The maximum number of web service containers Cloud Run will maintain.  
  *Default*: `1`

- **CLOUD_RUN_INIT_CPU**  
  The number of vCPUs assigned to the one-off Cloud Run job that runs management commands (`migrate`,
  `collectstatic`, and admin account creation).  
  *Default*: `1`

- **CLOUD_RUN_INIT_MEMORY**  
  The amount of memory assigned to the one-off management command job.  
  *Default*: `2Gi`

#### Background Tasks

- **CELERY_ENABLED**  
  Runs a Celery worker, a Celery scheduler and Memorystore for Redis for HydroServer's background tasks when set to
  `True`. When set to `False`, Terraform doesn't create those resources or the Serverless VPC connector (and removes
  them from an existing deployment), HydroServer's web service runs background tasks itself, and HydroServer caches in
  the database. The other settings in this section have no effect when this is `False`. Switching it removes or
  recreates Memorystore, which loses any queued tasks and starts the cache empty.  
  *Default*: `True`

- **CLOUD_RUN_WORKER_CPU**  
  The number of vCPUs assigned to each Celery worker container.  
  *Default*: `1`

- **CLOUD_RUN_WORKER_MEMORY**  
  The amount of memory assigned to each Celery worker container.  
  *Default*: `2Gi`

- **CLOUD_RUN_WORKER_INSTANCE_COUNT**  
  The number of Celery worker containers Cloud Run runs. Workers share one task queue, so adding containers increases
  how many background tasks run at once.  
  *Default*: `1`

- **CELERY_WORKER_CONCURRENCY**  
  The number of tasks each Celery worker container runs at once. Keep this close to the container's vCPU count unless
  tasks spend most of their time waiting on network or database calls.  
  *Default*: `2`

- **CLOUD_RUN_SCHEDULER_CPU**  
  The number of vCPUs assigned to the Celery scheduler container. Exactly one scheduler container always runs.  
  *Default*: `1`

- **CLOUD_RUN_SCHEDULER_MEMORY**  
  The amount of memory assigned to the Celery scheduler container.  
  *Default*: `2Gi`

- **REDIS_TIER**  
  The Memorystore for Redis service tier. `BASIC` runs a single node that is restarted with its data cleared during
  maintenance, which can leave the Celery worker unable to receive tasks until it's restarted (see
  [restart_services](#hydroserver-terraform-apply-workflow)). `STANDARD_HA` adds a replica and fails over during
  maintenance without losing data, at about twice the cost. Changing this value deletes and recreates the Redis
  instance, so queued tasks and cached data are lost and Redis is unavailable for several minutes.  
  *Default*: `BASIC`

- **REDIS_VERSION**  
  The Redis version used by Memorystore.  
  *Default*: `REDIS_7_0`

- **REDIS_MEMORY**  
  The amount of memory assigned to Redis, in gigabytes.  
  *Default*: `1`

#### Monitoring

- **NOTIFICATION_EMAILS**  
  A comma-separated list of email addresses that will receive Cloud Monitoring alert notifications (uptime, API error
  rate/latency, Cloud Run and Cloud SQL resource saturation, and Cloud SQL availability and backup failures). Unlike
  most other configuration variables, this one is never inherited from **SOURCE_ENVIRONMENT** and must be set per
  environment.  
  *Example*: `alice@example.org,bob@example.org`  
  *Default*: `` (no email notification channels are created)

- **ALERT_5XX_THRESHOLD**  
  The rate (requests/second, sustained over 5 minutes) of HTTP 5xx responses from the web service that will trigger a
  Cloud Monitoring alert.  
  *Default*: `1`

- **ALERT_4XX_THRESHOLD**  
  The rate (requests/second, sustained over 5 minutes) of HTTP 4xx responses from the web service that will trigger a
  Cloud Monitoring alert.  
  *Default*: `20`

- **ALERT_LATENCY_THRESHOLD_MS**  
  The p99 request latency (in milliseconds) that will trigger a Cloud Monitoring alert.  
  *Default*: `3000`

- **ALERT_CPU_UTILIZATION_THRESHOLD**  
  The CPU utilization (as a fraction of 1.0) that will trigger a Cloud Monitoring alert for Cloud Run and Cloud SQL.  
  *Default*: `0.8`

- **ALERT_MEMORY_UTILIZATION_THRESHOLD**  
  The memory utilization (as a fraction of 1.0) that will trigger a Cloud Monitoring alert for Cloud Run and Cloud
  SQL.  
  *Default*: `0.8`

- **ALERT_DISK_UTILIZATION_THRESHOLD**  
  The disk utilization (as a fraction of 1.0) that will trigger a Cloud Monitoring alert for Cloud SQL.  
  *Default*: `0.8`

#### Load Balancer and Cloud Armor

- **WEB_SERVICE_TIMEOUT**  
  The number of seconds the load balancer waits for a response from the web service before returning an error.  
  *Default*: `30`

- **CLOUD_ARMOR_RATE_LIMIT**  
  The number of requests per minute a single client IP can send to the web service before Cloud Armor responds with
  `429 Too Many Requests`. Clients behind a shared NAT, such as a group of sensors at one site, share this limit.
  Static and media files aren't counted.  
  *Default*: `1000`

- **CLOUD_ARMOR_AUTH_RATE_LIMIT**  
  The number of `POST` requests per minute a single client IP can send to `/accounts/` and `/identity/` (sign-in,
  signup, password reset and verification emails) before Cloud Armor responds with `429 Too Many Requests`.  
  *Default*: `30`

- **CLOUD_ARMOR_THROTTLE_ENABLED**  
  Throttles clients over **CLOUD_ARMOR_RATE_LIMIT**. When set to `false`, Cloud Armor only logs the requests it would
  throttle. See [Review Cloud Armor Logs](#review-cloud-armor-logs).  
  *Default*: `true`

- **CLOUD_ARMOR_AUTH_THROTTLE_ENABLED**  
  Throttles clients over **CLOUD_ARMOR_AUTH_RATE_LIMIT**. When set to `false`, Cloud Armor only logs the requests it
  would throttle.  
  *Default*: `true`

- **CLOUD_ARMOR_WAF_ENABLED**  
  Blocks requests that match Cloud Armor's WAF rules (Log4j and known CVE probes, vulnerability scanners, path
  traversal and HTTP protocol attacks) with `403 Forbidden`. When set to `false`, Cloud Armor only logs the requests it
  would block.  
  *Default*: `true`

#### Labels

- **GCP_PROJECT_LABEL**  
  The value of the `project` label added to every GCP resource Terraform creates that supports labels. Useful for
  cost allocation and organization policies. Label values can only contain lowercase letters, digits, dashes, and
  underscores.  
  *Default*: `hydroserver`

### HydroServer Terraform Apply Workflow

Every deployment is planned and reviewed before it's applied, using two runs of the *Apply HydroServer Deployment*
workflow:

1. **Plan.** Select *Run workflow*, choose the branch and environment, set *mode* to `plan`, then click *Run workflow*.
   When it finishes, open the run's summary. It shows the plan run ID, the change count, and the full plan.
2. **Review** the plan. If anything looks wrong, fix the configuration and plan again.
3. **Apply.** Run the workflow again on the same branch and environment, with *mode* set to `apply` and the plan run ID
   from step 1. Leave *migrate* and *collectstatic* checked unless the change is infrastructure-only. After a
   successful apply, the workflow runs `migrate` and then `collectstatic`, and the run fails if either command fails.

The apply run only applies the saved plan. It fails without changing anything if no plan run ID is given, the plan
doesn't exist or is older than 14 days, the plan was made on a different branch, or anything has been applied to the
environment since the plan was made. In those cases, run a new plan.

To restart the web, Celery worker, and Celery scheduler containers, for example when the worker stops picking up tasks
after losing its connection to Redis, check *restart_services* when running the plan. The plan summary notes the
restart, and applying the plan starts new containers for all three services. The web service switches over without
downtime, but tasks the worker is running at the time are interrupted. The restart is part of the saved plan, so
checking *restart_services* on an apply run fails the run.

For a new deployment:

1. Plan and apply as described above.
2. After the apply finishes successfully, GCP administrators should:
   - Make sure no organization policy blocks public access to the Cloud Run web service or the static and media
     buckets (for example, *Domain restricted sharing* or *Enforce public access prevention*). If one does, add an
     exception for this environment's `hs-web-<environment>` service and `hs-static-*` and `hs-media-*` buckets.
   - Create an **A record** in the domain's DNS pointing to the load balancer's IP address. The apply log prints it
     as `load_balancer_ip_address`. It's also listed under *Network Services* → *Load balancing* → *Frontends* in the
     Google Cloud console.
3. Update **PUBLIC_ACCESS_ENABLED** to `true` in the GitHub environment, then plan and apply again.
4. Wait for the SSL certificate to become `ACTIVE` (usually 15–60 minutes after the DNS record is in place), then
   verify HydroServer is running at the configured domain. Check the certificate's status with
   `gcloud compute ssl-certificates describe <GCP_SSL_CERTIFICATE_NAME> --global`.
5. [Create a HydroServer admin account](#create-a-hydroserver-admin-account), then see the
   [HydroServer documentation](https://hydroserver.org/hosting-and-deployment/how-to/using-the-administrator-dashboard.html)
   for completing the deployment.

## Update a HydroServer Deployment

1. Adjust GitHub environment variables described in the previous section as needed. To deploy a new HydroServer
   release, change **HYDROSERVER_VERSION**.
2. Plan, review, and apply using the *Apply HydroServer Deployment* workflow, as described in
   [HydroServer Terraform Apply Workflow](#hydroserver-terraform-apply-workflow).

## Run HydroServer Setup Commands

The *Apply HydroServer Deployment* workflow runs `migrate` and `collectstatic` after each apply. To run them again
without planning and applying (for example, after an apply where one of them failed):

1. Run the *Run HydroServer Setup Commands* workflow and select the environment.
2. Check *Apply database migrations* to run `migrate`, *Collect static files* to run `collectstatic`, or both. Both
   are unchecked by default, and the workflow does nothing if neither is checked.

Each command runs as an execution of the deployment's `hs-init-<environment>` Cloud Run job, using its current
HydroServer version. The run fails if the command fails. The command's output is in the job execution's logs in the
Google Cloud console.

## Create a HydroServer Admin Account

1. Ensure the GitHub environment has an **SMTP_URL** secret pointing to a working mail server, and an **AUTO_EMAIL**
   variable with the address to send from. HydroServer uses them to send password reset emails.
2. Run the *Create HydroServer Admin Account* workflow with the admin's email address. First and last name are
   optional and only used for new accounts.
   - If no account uses that email, an admin account is created without a password.
   - If an account already uses that email (including accounts created through third-party sign-in), it's promoted
     to admin and otherwise left unchanged.
3. For a new account, the admin goes to `<PROXY_BASE_URL>/reset-password`, enters their email, and follows the
   emailed link to set a password.

## Review Cloud Armor Logs

Cloud Armor blocks requests that match its WAF rules (Log4j and known CVE probes, vulnerability scanners, path
traversal and HTTP protocol attacks) with `403 Forbidden`, and throttles clients over **CLOUD_ARMOR_RATE_LIMIT** or
**CLOUD_ARMOR_AUTH_RATE_LIMIT** with `429 Too Many Requests`. These responses come from the load balancer, so they
don't appear in Cloud Run's request metrics or trigger the 4xx alert. To see them:

1. In the Google Cloud console, open **Logging → Logs Explorer** in the environment's project.
2. Run this query:
   ```
   resource.type="http_load_balancer"
   jsonPayload.enforcedSecurityPolicy.outcome="DENY"
   ```
   `jsonPayload.enforcedSecurityPolicy.priority` shows which rule matched: `1000` to `1030` are the WAF rules, `2000`
   is the account rate limit and `3000` is the general rate limit. `httpRequest.remoteIp` and
   `httpRequest.userAgent` identify the client.
3. If a legitimate client is being throttled, raise the matching rate limit variable and run the plan and apply
   workflow.

When **CLOUD_ARMOR_THROTTLE_ENABLED**, **CLOUD_ARMOR_AUTH_THROTTLE_ENABLED** or **CLOUD_ARMOR_WAF_ENABLED** is
`false`, the matching rules log what they would have done without blocking anything. To see those requests, query
`jsonPayload.previewSecurityPolicy` instead:

```
resource.type="http_load_balancer"
jsonPayload.previewSecurityPolicy.outcome="DENY"
```

Two rules in the HTTP protocol attack rule set are turned off because they block normal multipart file uploads:
`owasp-crs-v030301-id921120-protocolattack` and `owasp-crs-v030301-id921150-protocolattack`. They're listed in the
security policy in `terraform/routing.tf`.

## Stage Data to a HydroServer Deployment

1. Add a variable called **SOURCE_ENVIRONMENT** to the target environment's GitHub environment, with the source
   environment name as its value. This isn't needed when restoring a specific backup (see below).
2. Ensure **PREVENT_DATA_DELETION** in the target environment is set to `false`. The workflow will not run otherwise.
3. If the source environment is in a different GCP project, grant the target environment's Terraform service account
   the following roles in the source project:
   - Cloud SQL Viewer
   - Storage Object Viewer
4. Run the *Stage HydroServer Data from Source Environment* workflow. Select the target environment, then type its
   name again in the confirmation field. The workflow stops if the two don't match.  
   *Note*: This workflow will replace all existing data in the target deployment. The source deployment must have at
   least one Cloud SQL backup.

The workflow restores the source's latest Cloud SQL backup onto the target's instance, then resets the database
password to the target's own, so HydroServer reconnects without configuration changes. It also copies the source's
media files into the target's media bucket. The replacement is applied directly, without the plan and review steps.

To restore a specific Cloud SQL backup instead, enter it in *backup* as `<project-id>:<instance>:<backup-id>` (e.g.,
`my-project:hs-prod:1712345678901`). List an instance's backups and their IDs with
`gcloud sql backups list --instance=<instance> --project=<project-id>`. To roll the target back to one of its own
earlier backups, use the target's own project and instance (`hs-<environment>`). A backup in another project needs the
roles from *Step 3*. **SOURCE_ENVIRONMENT** isn't needed, and media files aren't copied. The backup must be
`SUCCESSFUL` and match what HydroServer expects: user `hsdbadmin`, database `hydroserver`, and the same PostgreSQL
major version as **CLOUD_SQL_DATABASE_VERSION**. The target instance's disk must also be at least as large as the
backup's instance's disk.

## Teardown a HydroServer Deployment

1. Ensure **PREVENT_DATA_DELETION** and **PREVENT_SERVICE_DELETION** in the GitHub environment are set to `false`,
   then plan and apply so deletion protection is turned off.
2. Run the *Teardown HydroServer Deployment* workflow. Select the environment, then type its name again in the
   confirmation field. The workflow stops if the two don't match.

Cloud SQL keeps a deleted instance's name reserved for up to a week, so a new deployment with the same environment name
may fail until then.

The apply, teardown, and stage data workflows can't run at the same time for the same environment. A second run waits
until the first one finishes. Only one run can wait at a time: starting a third run cancels the one that's waiting.

## Add Sign-In Provider Icons

HydroServer includes icons for GitHub, Google, Microsoft, and ORCID sign-in. To show an icon for another identity
provider, add a PNG file to the `provider-icons` folder in your repository, then plan and apply. Terraform uploads it
to the static bucket as `static/provider-icons/<file-name>`, where you can reference it in the provider's `icon`
setting. File names that match HydroServer's bundled icons are rejected, because `collectstatic` would overwrite them.

## Upgrade Terraform or Provider Versions

The Terraform version is pinned in the apply, teardown, and validate workflows (`terraform_version`), and provider
versions are locked in `terraform/.terraform.lock.hcl`. Workflows only use the versions in the lock file.

1. Change `terraform_version` in all three workflows, or the provider constraints in `terraform/main.tf`.
2. From the `terraform` directory, run `terraform init -backend=false -upgrade` to select the new provider versions,
   then `terraform providers lock -platform=linux_amd64 -platform=darwin_arm64` so the lock file has checksums for the
   GitHub Actions runners and macOS.
3. Run the *Apply HydroServer Deployment* workflow on a dev environment and confirm the plan shows no unexpected
   changes before deploying elsewhere.

## Test Changes to the Terraform Configuration

The *Validate Terraform* workflow runs on every pull request, and on pushes to `main` that change `terraform/`. It
checks formatting with `terraform fmt`, then runs `terraform validate` against the provider versions in the lock file.
It doesn't connect to GCP, so it catches syntax errors, broken references, and invalid arguments, but not missing IAM
permissions or values GCP rejects. To run the same checks locally, from the `terraform` directory:

```
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
```

Run `terraform fmt -recursive` to fix formatting. Test changes on a dev environment too: plan, confirm the plan shows
no unexpected changes, then apply it and verify HydroServer is running before deploying to other environments.

## Required IAM Permissions for the Terraform Service Account

[`iam/terraform-deployer-role.yaml`](iam/terraform-deployer-role.yaml) lists the permissions the deployer service
account needs, grouped by service:

- **Service accounts and project IAM**: Terraform creates one service account per environment
  (`hs-cloud-run-<environment>`) and grants it project roles for Cloud SQL, Cloud Run, and VPC access. This requires
  `resourcemanager.projects.setIamPolicy`, which lets the deployer change any IAM binding in the project, so host
  HydroServer in a project dedicated to it. The deployer also uses `iam.serviceAccounts.getAccessToken` to impersonate
  itself for the Terraform state backend.
- **HydroServer services**: Artifact Registry, Cloud Storage, Cloud SQL, Cloud Run, Secret Manager, Serverless VPC
  Access, Memorystore for Redis, Cloud Monitoring, and Cloud Logging metrics.
- **Load balancing**: backend services and buckets, URL maps, target proxies, forwarding rules, the global IP
  address, serverless network endpoint groups, Cloud Armor security policies, and read access to SSL certificates.
- **Terraform state**: the Cloud Storage permissions also cover reading and writing **TERRAFORM_BUCKET**.

Custom role permissions apply to the whole project, so unlike the AWS template's policy, they can't be limited to
resources named `hs-*`. If you change the Terraform configuration in your repository, you may need to add permissions
to the role as well. Update it with
`gcloud iam roles update hydroserverTerraform --project=<project-id> --file=iam/terraform-deployer-role.yaml`.

## Getting Help and Contributing

For help using HydroServer itself, see the [HydroServer documentation](https://hydroserver.org).

Bug reports and improvements to this template are welcome as issues and pull requests in this repository, and are
handled on a best-effort basis. Issues are public, so don't include secrets, GCP project IDs, or other details about a
specific deployment. Questions about a deployment created from this template, or changes made in your own repository,
are your organization's to support. See [About This Template](#about-this-template).

## License

This template is released under the [BSD 3-Clause License](LICENSE).
