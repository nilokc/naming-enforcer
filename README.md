# naming-enforcer

## **Purpose & Deployment Context**

This deployment is intended **after you have deployed/hosted the Azure Naming Tool (ANT)** and configured a **global naming JSON** that defines resource types, their short names, and other naming metadata.

The Azure Naming Tool itself is only a naming generator and configuration store. It **does not enforce naming directly inside Azure** and it has **no direct integration or “bridge” into Azure Policy** or the Azure control plane.

In other words:

- **Azure Naming Tool = Recommends names**
- **Azure = Accepts or rejects resource creation**

By default, there is **no enforcement mechanism** that stops Azure users from ignoring ANT and creating resources with inconsistent or non-compliant names.

---

## **What This Script Solves**

This script fills the **missing enforcement layer** between what ANT defines and what Azure allows.

It does this by:

1. Loading the ANT global JSON
2. Generating **Azure Policy Definitions** for each enabled resource type
3. Bundling them into an **Azure Policy Initiative (Policy Set)**
4. Assigning that initiative at **subscription scope**

This effectively turns your ANT configuration into **enforceable Azure governance rules**.

---

## **Why This is Necessary**

Because Azure Portal does not natively consume ANT output, you need a mechanism to:

- Convert **ANT resource types → Azure Policy rules**
- Convert **ANT short names → prefix naming rules**
- Convert **ANT department tokens → allowed patterns**
- Apply everything consistently across the subscription

Without this script, **ANT remains purely advisory**.

---

## **Deployment Outcome**

Once deployed:

- All **enabled resource types** from your ANT JSON become **governed by Azure Policy**
- Users trying to create a resource with a wrong name (based on ANT rules) will get a **policy error**
- Naming consistency is enforced at **subscription level**
- ANT becomes **operationally meaningful** instead of just a UI tool

---

## **Prerequisites**

- **PowerShell 7+** (recommended)
- **A Managed Identity** is available and enabled

  That identity must have:
  - `Reader` or `Storage Blob Data Reader` rights on the **Storage Account / Container / Blob**
  - Sufficient subscription permissions to:
    - Create/Update **Policy Definitions**
    - Create/Update **Policy Set Definitions (initiatives)**
    - Create/Remove **Policy Assignments**

- **Az PowerShell module installed**

  ```powershell
  Install-Module Az -Scope CurrentUser




## **Running the Script**
-Clone this repository.
-Update the top of the script with your values:
  SubscriptionId
  StorageAccountName
  ContainerName
  BlobName
Ensure the managed identity has the required permissions.
Run the script from a context where the managed identity is available, e.g.:
  -Azure Automation Runbook (Managed Identity)
  -Azure VM with system-assigned/user-assigned Managed Identity
  -Azure Functions with Managed Identity

The script will:
-Connect to Azure
-Load the global json from your ant ui (in my case this .json file is located in storage account's blob)
-Generate/Update policy definitions
-Generate/Update the initiative
-Assign the initiative at subscription level (This code will enforce naming conventions only for subscription id you run)
-Print basic verification info
- Enforced regex according to this setup is -> 
<short>-<Department>-<anything>

Note: short comes from global config file of azure naming tool such as:

<short>-<Department>-<anything>

$short = "vm"
$Departments = @("IT", "Finance", "HR", "DEV")
These names match the enforced pattern:

-vm-IT-prod01	correct short + dept + suffix

-vm-IT-001	    suffix can be anything

-vm-Finance-payroll01	dept is valid

-vm-HR-windows10	dept is valid

-vm-DEV-lab-machine	dept is valid

-vm-IT	(Not valid — needs suffix, see below)


## **Security Notes**

- This script does **not** contain secrets, client IDs, client secrets, or certificate materials.
- Authentication is done via **Managed Identity**, which is considered a secure method for automation scenarios.
- Ensure the managed identity follows the **principle of least privilege**:
  - Minimum required: `Storage Blob Data Reader` (for Global JSON retrieval) and policy-related permissions on the subscription.
- The script enforces naming via **Azure Policy** using the `deny` effect, which can block resource creation.
- Consider testing in a **non-production subscription** before rollout to avoid interruptions.
- Do **not** store real ANT configurations containing internal names or project codes in a public repo.
- If you need to store ANT JSON in a repo, sanitize or redact sensitive naming data first.


