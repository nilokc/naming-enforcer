# ==== Parameters ====
$SubscriptionId = "Enter your subscription id here"
$StorageAccountName = "Enter your storage account name"
$ContainerName = "Enter your container name"
$BlobName = "Enter your configured global ant json file name"

# ==== Config ====
$Departments = @('Finance', 'HR', 'IT', 'DEV')         
$PolicyPrefix = "naming-policy"                       
$InitiativeName = "naming-policy-initiative"
$InitiativeDisp = "Enforce Azure Resource Naming Standards"

# Only enforce top-level provider/type (skip subresources / noise)
# Only enforce top-level provider/type (skip subresources / noise / unwanted types)
# Only enforce top-level provider/type (skip subresources / noise / unwanted types)
$SkipContains = @(
  '/identityProviders', '/apis', '/api-version-sets', '/operations', '/policies',
  '/backends', '/loggers', '/schemas', '/products', '/users', '/groups',
  'Microsoft.Automation/automationAccounts',   # exclude Automation Accounts (and jobs inside)
  'Microsoft.Logic/workflows',                 # exclude Logic Apps
  'Microsoft.Authorization/',                  # exclude Policies/Assignments
  'Microsoft.Compute/virtualMachines',         # exclude VMs
  'Microsoft.Storage/storageAccounts',         # exclude Storage Accounts
  'Microsoft.KeyVault/vaults',                 # exclude Key Vaults
  'Microsoft.Storage/storageContainers',       # exclude Blob Containers
  'Microsoft.Storage/blobServices',            # exclude Blob Services
  'Microsoft.Storage/storageAccounts/inventoryPolicies'  # exclude Blob inventory configs
)



# ==== Connect & context ====

Write - Output "== Connect and set context =="

# Login with Managed Identity
Connect - AzAccount - Identity - ErrorAction Stop | Out - Null

# Force the correct subscription
try
{
    Set - AzContext - SubscriptionId $SubscriptionId - ErrorAction Stop | Out - Null
}
catch
{
    throw "❌ Failed to set context to subscription $SubscriptionId. Error: $($_.Exception.Message)"
}

# Verify subscription
$currentSub = (Get - AzContext).Subscription.Id
if ($currentSub - ne $SubscriptionId) {
    throw "❌ Context mismatch: expected $SubscriptionId but got $currentSub"
}

Write - Output "✅ Using subscription: $currentSub"

# ---------- Helpers ----------
function Should-IncludeType([string] $res) {
    if ([string]::IsNullOrWhiteSpace($res)) { return $false }
foreach ($s in $SkipContains) { if ($res.ToLower().Contains($s.ToLower())) { return $false } }
    return ($res.Split('/').Count - eq 2)
}
function To-FQType([string] $res) {
    if (-not $res) { return $null }
    $res = ($res.Trim() - replace '/+','/')
    $parts = $res.Split('/')
    if ($parts.Count - lt 2) { return $null }
    $prov = $parts[0].Trim()
    if ($prov - notmatch '^Microsoft\.') { $prov = "Microsoft.$prov" }
    $type = ($parts[1..($parts.Count - 1)] -join '/').Trim()
    return "$prov/$type"
}

# ---------- Load JSON from Blob ----------
Write - Output "== Load type/abbr map from blob =="
$ctx = New - AzStorageContext - StorageAccountName $StorageAccountName - UseConnectedAccount - ErrorAction Stop
$blob = Get-AzStorageBlob -Container $ContainerName -Blob $BlobName -Context $ctx -ErrorAction Stop
if (-not $blob) { throw "Blob not found: $ContainerName/$BlobName" }

$ms = New - Object System.IO.MemoryStream
$blob.ICloudBlob.DownloadToStream($ms); $null = $ms.Seek(0, 'Begin')
$sr = New - Object System.IO.StreamReader($ms)
$jsonText = $sr.ReadToEnd(); $sr.Dispose(); $ms.Dispose()

try { $ant = $jsonText | ConvertFrom - Json - ErrorAction Stop }
catch { throw "JSON parse error for ${BlobName}: $($_.Exception.Message)" }

# ---------- Normalize rows (Enabled + Resource + ShortName, top-level only) ----------
$rowsUnsorted = foreach ($r in @($ant)) {
    if (-not $r.Enabled) { continue }
    if (-not $r.Resource - or - not $r.ShortName) { continue }
if (-not(Should - IncludeType $r.Resource)) { continue }
    $fq = To - FQType $r.Resource
    if (-not $fq) { continue }

    # --- SKIP: prevent self-blocking on policy/control-plane resources ---
    if ($fq - like 'Microsoft.Authorization/*') { continue }

[PSCustomObject]@{
    type = $fq
        short = "$($r.ShortName)".ToLower()
    }
}
$rows = $rowsUnsorted | Where - Object { $_ } | Sort - Object - Property type - Unique
if (-not $rows - or $rows.Count - eq 0) { throw "No enforceable resource types found after filtering. Check JSON content." }

Write - Output "Loaded $($rows.Count) resource types to enforce (from $BlobName)."
$rows | Select - Object - First 10 | ForEach - Object { Write - Output("  • {0} => abbr '{1}'" - f $_.type, $_.short) }
if ($rows.Count - gt 10) { Write - Output("  … (+{0} more)" - f($rows.Count - 10)) }

# ---------- Create/Update policy definitions (one per resource type) ----------
$defIds = @()
foreach ($row in $rows) {
    # OR list of allowed prefixes: <short>-<dept>-*
    $likeConditions = foreach ($dept in $Departments) {
        @{ field = 'name'; like = "$($row.short)-$dept-*" }
    }

    $rule = @{
    if = @{
        allOf = @(
                @{ field = 'type'; equals = $row.type },
                @{ not = @{ anyOf = $likeConditions } }   # deny if none match (OR logic)
            )
        }
    then = @{ effect = 'deny' }
}

    $defName = "$PolicyPrefix-$($row.short)"   # stable per short name
    $display = "Naming: $($row.type) must start '$($row.short)-<dept>-'"
    $prefixes = ($Departments | ForEach - Object { "$($row.short)-$_-" }) -join ', '
    $desc = "Deny $($row.type) names not starting with one of: $prefixes."

    $defParams = @{
    Name = $defName
    DisplayName = $display
    Description = $desc
    Policy = ($rule | ConvertTo - Json - Depth 30 - Compress)
        Mode = 'All'
        Metadata = (@{ category = 'Naming'; short = $row.short; depts = $Departments } | ConvertTo - Json - Compress)
    }

    $existing = Get - AzPolicyDefinition - Name $defName - ErrorAction SilentlyContinue
    if ($existing) {
        Set-AzPolicyDefinition @defParams | Out-Null
        Write-Output "Updated policy: $defName"
    } else
{
    New - AzPolicyDefinition @defParams | Out - Null
        Write - Output "Created policy: $defName"
    }

    $def = Get - AzPolicyDefinition - Name $defName - ErrorAction Stop
    $defIds += $def.PolicyDefinitionId
}

# ---------- Create/Update initiative with all the policies ----------
$policyDefRefs = $defIds | ForEach - Object { @{ policyDefinitionId = $_ } }
$policyDefRefsJson = $policyDefRefs | ConvertTo - Json - Depth 10 - Compress

$setDescription = "Deny resource creation when names don’t follow <short>-<dept>-<project>, using abbreviations from blob."
$setMetadata = @{ category = "Naming" }
$setMetadataJson = $setMetadata | ConvertTo - Json - Depth 5 - Compress

$setDefParams = @{
    Name = $InitiativeName
    DisplayName = $InitiativeDisp
    Description = $setDescription
    PolicyDefinition = $policyDefRefsJson
    Metadata = $setMetadataJson
}

$existingSet = Get - AzPolicySetDefinition - Name $InitiativeName - ErrorAction SilentlyContinue
if ($existingSet) {
    Set-AzPolicySetDefinition @setDefParams | Out-Null
    Write-Output "Updated initiative: $InitiativeName"
} else
{
    New - AzPolicySetDefinition @setDefParams | Out - Null
    Write - Output "Created initiative: $InitiativeName"
}

# ---------- Assign the initiative (always enforced) ----------
$scope = "/subscriptions/$SubscriptionId"
$assignName = "$InitiativeName-assignment"

$existingAssign = Get - AzPolicyAssignment - Name $assignName - Scope $scope - ErrorAction SilentlyContinue
if ($existingAssign) {
    Remove-AzPolicyAssignment -Name $assignName -Scope $scope -Force -ErrorAction SilentlyContinue
    Write-Output "Removed existing assignment: $assignName"
}

$initiativeObj = Get - AzPolicySetDefinition - Name $InitiativeName - ErrorAction Stop
New-AzPolicyAssignment -Name $assignName -DisplayName $InitiativeDisp -Scope $scope -PolicySetDefinition $initiativeObj | Out-Null
Write-Output ("Assigned initiative '{0}' with {1} policy/part(s) to {2}." -f $InitiativeDisp, $defIds.Count, $scope)

# ---------- Verify ----------
Write-Output "== Quick verify =="
$actualCount = (Get-AzPolicySetDefinition -Name $InitiativeName -ErrorAction Stop).Properties.PolicyDefinitions.Count
Write-Output "Initiative contains $actualCount policy reference(s) (expected $($defIds.Count))."
(Get-AzPolicyAssignment -Name $assignName -Scope $scope -ErrorAction Stop) | Select-Object Name, Scope

Write-Output "Done."