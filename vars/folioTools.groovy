import hudson.util.Secret
import groovy.json.JsonOutput
import java.util.regex.Pattern
import org.folio.Constants
import org.folio.utilities.Logger
import org.folio.utilities.RestClient

void deleteOpenSearchIndices(String cluster, String namespace) {
  String opensearch_url = kubectl.getSecretValue(namespace, 'opensearch-credentials', 'ELASTICSEARCH_URL')
  String opensearch_username = kubectl.getSecretValue(namespace, 'opensearch-credentials', 'ELASTICSEARCH_USERNAME')
  String opensearch_password = kubectl.getSecretValue(namespace, 'opensearch-credentials', 'ELASTICSEARCH_PASSWORD')
  //TODO This is unsafe, we should change this approach after Jenkins migration
  String delete_indices_command = "curl -u ${opensearch_username}:${opensearch_password} -X DELETE ${opensearch_url}/${cluster}-${namespace}_*"

  kubectl.runPodWithCommand("${namespace}", 'curl', Constants.ECR_FOLIO_REPOSITORY + '/curl:7.88.1')
  kubectl.waitPodIsRunning("${namespace}", 'curl')
  kubectl.execCommand("${namespace}", 'curl', delete_indices_command)
  kubectl.deletePod("${namespace}", 'curl')
}

void deleteKafkaTopics(String cluster, String namespace) {
  String kafka_host = kubectl.getSecretValue(namespace, 'kafka-credentials', 'KAFKA_HOST')
  String kafka_port = kubectl.getSecretValue(namespace, 'kafka-credentials', 'KAFKA_PORT')
  String delete_topic_command = "kafka-topics.sh --bootstrap-server ${kafka_host}:${kafka_port} --delete --topic ${cluster}-${namespace}.*"

  kubectl.runPodWithCommand("${namespace}", 'kafka', Constants.ECR_FOLIO_REPOSITORY + '/kafka:3.5.0')
  kubectl.waitPodIsRunning("${namespace}", 'kafka')
  retry(3) {
    kubectl.execCommand("${namespace}", 'kafka', delete_topic_command)
  }
  kubectl.deletePod("${namespace}", 'kafka')
}

void deleteRoute53Records(String cluster, String namespace) {
  if (!cluster?.trim() || !namespace?.trim()) {
    error("deleteRoute53Records: cluster and namespace must not be empty")
  }

  String nameFilter = "${cluster}-${namespace}"
  List recordSets = []

  // Records are named <prefix>-<cluster>-<namespace>-<service>.ci.folio.org,
  // where <prefix> may be empty, cname-, ecs-, fs02-, etc. Match the
  // cluster-namespace as a whole label (followed by '-' or '.') so that a
  // namespace like 'snapshot' does not also match 'snapshot2'.
  Pattern recordPattern = Pattern.compile(Pattern.quote(nameFilter) + '(?=[.-])')

  // list-resource-record-sets returns at most 300 records per page, so paginate
  // explicitly with --max-items/--starting-token to gather every record in the
  // hosted zone regardless of the AWS CLI's auto-pagination behavior.
  String nextToken = null
  while (true) {
    String tokenArgs = nextToken ? "--starting-token '${nextToken}'" : ''
    String pageJson = sh(
      script: """aws route53 list-resource-record-sets \
        --hosted-zone-id ${Constants.ROUTE53_CI_HOSTED_ZONE_ID} \
        --max-items 300 \
        ${tokenArgs} \
        --output json""",
      returnStdout: true
    ).trim()

    def page = readJSON(text: pageJson)
    page.ResourceRecordSets.each { record ->
      if (record.Name && recordPattern.matcher(record.Name).find()) {
        recordSets.add(record)
      }
    }

    nextToken = page.NextToken
    if (!nextToken) {
      break
    }
  }

  if (recordSets.isEmpty()) {
    echo "No Route53 records found for ${cluster}-${namespace}"
    return
  }

  echo "Deleting ${recordSets.size()} Route53 records for ${cluster}-${namespace}"
  def changes = recordSets.collect { record -> [Action: 'DELETE', ResourceRecordSet: record] }
  String changeBatchFile = "/tmp/route53-delete-${cluster}-${namespace}.json"
  try {
    writeJSON(file: changeBatchFile, json: [Changes: changes])
    sh(script: """aws route53 change-resource-record-sets \
      --hosted-zone-id ${Constants.ROUTE53_CI_HOSTED_ZONE_ID} \
      --change-batch file://${changeBatchFile}""")
  } finally {
    sh(script: "rm -f ${changeBatchFile}")
  }
}

void stsKafkaLag(String cluster, String namespace, String tenantId, String moduleVersion = '') {
  folioHelm.withKubeConfig(cluster) {
    Logger logger = new Logger(this, 'CapabilitiesChecker')
    String kafka_host = kubectl.getSecretValue(namespace, namespace == 'cikarate' ? 'kafka-credentials-2' : 'kafka-credentials', 'KAFKA_HOST')
    String kafka_port = kubectl.getSecretValue(namespace, namespace == 'cikarate' ? 'kafka-credentials-2' : 'kafka-credentials', 'KAFKA_PORT')
    String bootstrapServer = "${kafka_host}:${kafka_port}"
    def status = sh(script: "kubectl get pod kafka-sh --ignore-not-found=true --namespace ${namespace}", returnStdout: true).trim()
    if (status == '') {
      kubectl.runPodWithCommand("${namespace}", 'kafka-sh', Constants.ECR_FOLIO_REPOSITORY + '/kafka:3.5.0', 'sleep 60m')
      kubectl.waitPodIsRunning("${namespace}", 'kafka-sh')
    }

    // Newer mod-roles-keycloak releases suffix the consumer group with the module version
    // ("<base>-<version>"), older ones use the bare "<base>" name. Discover the real group name
    // from Kafka instead of assuming it:
    //   1. "<base>-<moduleVersion>" if it exists
    //   2. bare "<base>" if it exists
    //   3. otherwise the only/last "<base>-*" group found (e.g. version passed in doesn't match)
    //   4. nothing found -> bare "<base>" (previous behaviour; the retry logic below handles it)
    String groupBase = "${cluster}-${namespace}-mod-roles-keycloak-capability-group".toString()
    String groupPrefix = groupBase + '-'
    String existingGroups = kubectl.execCommand("${namespace}", 'kafka-sh', "kafka-consumer-groups.sh --bootstrap-server ${bootstrapServer} --list")
    List<String> candidates = (existingGroups ?: '').readLines().collect { it.trim() }.findAll { it == groupBase || it.startsWith(groupPrefix) }

    String versionedGroup = moduleVersion ? (groupPrefix + moduleVersion) : ''
    String group
    if (versionedGroup && candidates.contains(versionedGroup)) {
      group = versionedGroup
    } else if (candidates.contains(groupBase)) {
      group = groupBase
    } else if (candidates) {
      if (candidates.size() > 1) {
        logger.debug("Multiple consumer groups match ${groupPrefix}*: ${candidates}, none equals the expected one")
      }
      group = candidates.sort().last()
    } else {
      logger.debug("No consumer group matching ${groupBase}[-*] found, defaulting to ${groupBase}")
      group = groupBase
    }
    logger.debug("Using consumer group: ${group}")

    String lag = "kafka-consumer-groups.sh --bootstrap-server ${bootstrapServer} --describe --group ${group} | awk '\$6 ~ /^[0-9]+\$/ {sum += \$6} END {print sum}'"

    def check = kubectl.execCommand("${namespace}", 'kafka-sh', "${lag}")

    if (check ==~ /^\d+$/) {
      while (check.toInteger() != 0) {
        logger.debug("Waiting for capabilities to be propagated on tenant: ${tenantId}\nCurrent lag: ${check}")
        sleep time: 30, unit: 'SECONDS'
        check = kubectl.execCommand("${namespace}", 'kafka-sh', "${lag}")
        if (check.contains("0\n0")) {
          check = check.tokenize()[0]
        }
      }
    } else {
      logger.debug("Kafka lag value is not a valid number: ${check}")
      kubectl.deletePod("${namespace}", 'kafka-sh', false)
      stsKafkaLag(cluster, namespace, tenantId, moduleVersion)
    }
    kubectl.deletePod("${namespace}", 'kafka-sh', false)
  }
}

List getGitHubTeamsIds(String teams) {
  withCredentials([usernamePassword(credentialsId: Constants.PRIVATE_GITHUB_CREDENTIALS_ID, passwordVariable: 'token', usernameVariable: 'username')]) {
    String url = "https://api.github.com/orgs/folio-org/teams?per_page=100"
    Map headers = ["Authorization": "Bearer ${token}"]
    List response = new RestClient(this).get(url, headers).body

    List ids = []
    teams.replaceAll("\\s", "").tokenize(',').each { team ->
      if (team != 'null') {
        try {
          ids.add(response.find { it["name"] == team }["id"])
        } catch (e) {
          println(e.getMessage())
        }
      }
    }
    return ids.unique()
  }
}

/**
 * Validate parameters map
 * @param params
 * @param excludeParams
 */
void validateParams(Map params, List excludeParams) {
  params.each { key, value ->
    def valToCheck
    if (value instanceof Secret) {
      valToCheck = value.getPlainText()
    } else {
      valToCheck = value
    }

    if (!excludeParams.contains(key) && (!valToCheck || valToCheck.trim() == '')) {
      error("Value for key '${key}' is missing or empty.")
    }
  }
}

/**
 * Evaluate groovy expression
 * @param expression groovy expression
 * @param parameters parameters
 * @return result
 */
static def eval(String expression, Map<String, Object> parameters) {
  Binding b = new Binding()
  parameters.each { k, v -> b.setVariable(k, v)
  }
  GroovyShell sh = new GroovyShell(b)
  return sh.evaluate(expression)
}

String generateRandomDigits(int length) {
  (1..length).collect { (int) (Math.random() * 10) }.join()
}

String getPipelineBranch() {
  return scm.branches[0].name - "*/"
}

String generateRandomString(int length) {
  return new Random().with { r ->
    List pool = ('a'..'z') + ('A'..'Z')
    (1..length).collect { pool[r.nextInt(pool.size())] }.join('')
  }
}

def getRancherProjectInfo(String project) {
  withCredentials([string(credentialsId: Constants.RANCHER_TOKEN_ID, variable: 'RANCHER_TOKEN')]) {
    Map rancher_headers = ["Content-Type": "application/json", "Authorization": "Bearer ${env.RANCHER_TOKEN}"]
    return new RestClient(this).get("${Constants.RANCHER_API_URL}/projects?name=${project.trim()}", rancher_headers).body['data']['id']
  }
}

def addGithubTeamsToRancherProjectMembersList(String teams, String project) {
  Constants.AWS_EKS_DEV_NAMESPACES.add('snapshot')
  Constants.AWS_EKS_DEV_NAMESPACES.add('snapshot2')
  if (project.trim() in Constants.AWS_EKS_DEV_NAMESPACES || project.trim() == 'sprint') {
    RestClient client = new RestClient(this)
    def members = getGitHubTeamsIds(teams)
    withCredentials([string(credentialsId: Constants.RANCHER_TOKEN_ID, variable: 'RANCHER_TOKEN')]) {
      Map rancher_headers = ["Content-Type": "application/json", "Authorization": "Bearer ${env.RANCHER_TOKEN}"]
      def projects = getRancherProjectInfo(project)
      projects.each { projectInfo ->
        members.each { member ->
          client.post(Constants.RANCHER_API_URL + "/projectroletemplatebindings", ["roleTemplateId"  : project == 'sprint' ? 'read-only' : "project-member",
                                                                                   "projectId"       : projectInfo,
                                                                                   "groupPrincipalId": "${Constants.RANCHER_AUTH_PROVIDER}_team://${member}".toString()], rancher_headers)
        }
      }
    }
  } else {
    folioPrint.colored("Skipping adding teams to project members list for ${project}\nReason: ${project} is not in ${Constants.AWS_EKS_DEV_NAMESPACES}", "red")
  }
}

void deleteSSMParameters(String cluster, String namespace) {
  folioHelm.withK8sClient {
    deleteSSMParametersByPattern("${cluster}-${namespace}_")
  }
}

void deleteSSMParametersByPattern(String pattern) {
  def ssm_params = ""
  retry(5) {
    try {
      ssm_params = sh(script: """aws ssm describe-parameters --parameter-filters "Key=Name,Option=Contains,Values=${pattern}" --query Parameters[].Name --output text --region ${Constants.AWS_REGION}""", returnStdout: true).trim()
    } catch (Exception e) {
      if (e.getMessage().contains('ThrottlingException') || e.getMessage().contains('Rate exceeded')) {
        echo "AWS SSM throttling detected, retrying with exponential backoff..."
        sleep(time: (2 ** (currentBuild.getNumber() % 4)) * 5, unit: 'SECONDS')
        throw e
      } else {
        throw e
      }
    }
  }

  if (ssm_params) {
    int Limit = 5
    ssm_params.tokenize().collate(Limit).each { ssm_param ->
      def branches = [:]
      ssm_param.each { param ->
        branches[param.toString().trim()] = {
          retry(3) {
            try {
              sh(script: "aws ssm delete-parameter --name ${param.toString().trim()} --region ${Constants.AWS_REGION} || true", returnStdout: true)
            } catch (Exception e) {
              if (e.getMessage().contains('ThrottlingException') || e.getMessage().contains('Rate exceeded')) {
                sleep(time: 3, unit: 'SECONDS')
                throw e
              }
            }
          }
        }
      }
      parallel branches
      sleep(10)
    }
    buildDescription("#parameters deleted: ${ssm_params.tokenize().size()}")
  } else {
    echo "No SSM parameters found for pattern: ${pattern}"
  }
}

// Deletes SSM parameters for test tenants that have an alphanumeric suffix after a known prefix
// (e.g. university77c7b0dab1), while preserving bare real-tenant params (e.g. university).
void deleteTestTenantSSMParameters(String cluster, String namespace, List tenantPrefixes) {
  String clusterNs = "${cluster}-${namespace}"
  int totalDeleted = 0

  tenantPrefixes.each { prefix ->
    String searchPattern = "${clusterNs}_${prefix}"
    def rawOutput = ""

    retry(5) {
      try {
        rawOutput = sh(script: """aws ssm describe-parameters --parameter-filters "Key=Name,Option=Contains,Values=${searchPattern}" --query Parameters[].Name --output text --region ${Constants.AWS_REGION}""", returnStdout: true).trim()
      } catch (Exception e) {
        if (e.getMessage().contains('ThrottlingException') || e.getMessage().contains('Rate exceeded')) {
          echo "AWS SSM throttling detected, retrying with exponential backoff..."
          sleep(time: (2 ** (currentBuild.getNumber() % 4)) * 5, unit: 'SECONDS')
          throw e
        } else {
          throw e
        }
      }
    }

    if (!rawOutput) {
      echo "No SSM parameters found for pattern: ${searchPattern}"
      return
    }

    // param format: folio-edev-<namespace>_<tenant>_<module>
    // only delete if the tenant part is longer than the bare prefix (i.e. has a generated suffix)
    List toDelete = rawOutput.tokenize().findAll { paramName ->
      String tenant = paramName.substring(clusterNs.length() + 1).split('_')[0]
      return tenant.length() > prefix.length()
    }

    if (!toDelete) {
      echo "No test tenant parameters to delete for pattern: ${searchPattern} (all matched params are bare real tenants)"
      return
    }

    echo "Deleting ${toDelete.size()} test tenant SSM parameters matching: ${searchPattern}*"
    toDelete.collate(10).each { batch ->
      def branches = [:]
      batch.each { param ->
        branches[param.toString().trim()] = {
          retry(3) {
            try {
              sh(script: "aws ssm delete-parameter --name ${param.toString().trim()} --region ${Constants.AWS_REGION} || true", returnStdout: true)
            } catch (Exception e) {
              if (e.getMessage().contains('ThrottlingException') || e.getMessage().contains('Rate exceeded')) {
                sleep(time: 3, unit: 'SECONDS')
                throw e
              }
            }
          }
        }
      }
      parallel branches
      sleep(5)
    }
    totalDeleted += toDelete.size()
  }

  return totalDeleted
}

void karateTenantsCleanUp(String cluster, String namespace, String gatewayType = 'kong') {
  String gatewayHost = "${cluster}-${namespace}-${gatewayType ?: 'kong'}"
  String url = "https://${cluster}-${namespace}-keycloak.ci.folio.org/realms/master/protocol/openid-connect/token"
  String body = "grant_type=client_credentials&client_id=folio-backend-admin-client&client_secret=SecretPassword"

  def tokenResp = sh(script: "curl -s -X POST -d \"${body}\" \"${url}\"", returnStdout: true).trim()

  echo "Token response: ${tokenResp}"

  def tokenJson = readJSON(text: tokenResp)
  String token = tokenJson.access_token

  if (!token) {
    error("Failed to obtain access token from Keycloak. Response: ${tokenResp}")
  }

  String tenantsUrl = "https://${gatewayHost}.ci.folio.org/tenants?limit=500"
  def tenantsResp = sh(script: "curl -s -H 'Authorization: Bearer ${token}' '${tenantsUrl}'", returnStdout: true).trim()
  def tenantsJson = readJSON(text: tenantsResp)

  tenantsJson.tenants.each { tenantObj ->
    String tenantName = tenantObj.name
    String tenantId = tenantObj.id
    if (tenantName ==~ /(?i)^(university|central|college|consortium|testtenant)[a-z0-9]+$/) {
      String entitlementsUrl = "https://${gatewayHost}.ci.folio.org/entitlements?query=tenantId==${tenantId}&limit=500"
      def entitlementsResp = sh(script: "curl -s -H 'Authorization: Bearer ${token}' '${entitlementsUrl}'", returnStdout: true).trim()
      def entitlementsJson = readJSON(text: entitlementsResp)
      List applications = (entitlementsJson.entitlements ?: []).collect { entitlement ->
        if (entitlement?.applicationId) {
          return entitlement.applicationId.toString()
        }
        if (entitlement?.application?.id) {
          return entitlement.application.id.toString()
        }
        return null
      }.findAll { it }.unique()

      if (!applications.isEmpty()) {
        String uninstallPayload = JsonOutput.toJson([tenantId: tenantId, applications: applications])
        String uninstallPayloadFile = "entitlements-uninstall-${tenantId}.json"
        writeFile(file: uninstallPayloadFile, text: uninstallPayload)
        def uninstallResp = sh(script: "curl -s -X DELETE -H 'Authorization: Bearer ${token}' -H 'x-okapi-token: ${token}' -H 'Content-Type: application/json' 'https://${gatewayHost}.ci.folio.org/entitlements?purge=true&ignoreErrors=true' --data @${uninstallPayloadFile}", returnStdout: true).trim()
        sh(script: "rm -f ${uninstallPayloadFile}", returnStdout: false)
        echo "Entitlements uninstall response for tenant ${tenantName}: ${uninstallResp}"
      }

      println "Deleting tenant: ${tenantName} (ID: ${tenantId})"
      String deleteUrl = "https://${gatewayHost}.ci.folio.org/tenants/${tenantId}?purge=true"
      sh(script: "curl -s -X DELETE -H 'Authorization: Bearer ${token}' '${deleteUrl}'", returnStdout: false)
    }
  }
  folioPrint.colored("Karate tenants cleanup completed for cluster: ${cluster}, namespace: ${namespace}" as String, "green")
}

void karateTenantsCleanUpUnified(String kongURL, String keycloakURL, String clientId, String clientSecret) {
  clientId = (clientId ?: '').trim()
  clientSecret = (clientSecret ?: '').trim()

  if (!clientSecret) {
    error('CLIENT_SECRET is empty. Set a valid Keycloak client secret.')
  }

  echo "Attempting to authenticate with Keycloak"
  echo "Keycloak URL: ${keycloakURL}"
  echo "Client ID: ${clientId}"

  String url = "${keycloakURL}/realms/master/protocol/openid-connect/token"
  String body = "grant_type=client_credentials&client_id=${clientId}&client_secret=${clientSecret}"

  def tokenResp = sh(script: "curl -s -X POST -d \"${body}\" \"${url}\"", returnStdout: true).trim()

  echo "Token response: ${tokenResp}"

  def tokenJson = readJSON(text: tokenResp)

  if (tokenJson.error) {
    error("Failed to obtain access token from Keycloak.\nError: ${tokenJson.error}\nDescription: ${tokenJson.error_description}\nKeycloak URL: ${keycloakURL}\nClient ID: ${clientId}")
  }

  String token = tokenJson.access_token

  if (!token) {
    error("Failed to obtain access token from Keycloak. Response: ${tokenResp}")
  }

  String tenantsUrl = "${kongURL}/tenants?limit=500"
  def tenantsResp = sh(script: "curl -s -H 'Authorization: Bearer ${token}' '${tenantsUrl}'", returnStdout: true).trim()
  def tenantsJson = readJSON(text: tenantsResp)

  tenantsJson.tenants.each { tenantObj ->
    String tenantName = tenantObj.name
    String tenantId = tenantObj.id
    if (tenantName ==~ /(?i)^(university|central|college|consortium|testtenant)[a-z0-9]+$/) {
      String entitlementsUrl = "${kongURL}/entitlements?query=tenantId==${tenantId}&limit=500"
      def entitlementsResp = sh(script: "curl -s -H 'Authorization: Bearer ${token}' '${entitlementsUrl}'", returnStdout: true).trim()
      def entitlementsJson = readJSON(text: entitlementsResp)
      List applications = (entitlementsJson.entitlements ?: []).collect { entitlement ->
        if (entitlement?.applicationId) {
          return entitlement.applicationId.toString()
        }
        if (entitlement?.application?.id) {
          return entitlement.application.id.toString()
        }
        return null
      }.findAll { it }.unique()

      if (!applications.isEmpty()) {
        String uninstallPayload = JsonOutput.toJson([tenantId: tenantId, applications: applications])
        String uninstallPayloadFile = "entitlements-uninstall-${tenantId}.json"
        writeFile(file: uninstallPayloadFile, text: uninstallPayload)
        def uninstallResp = sh(script: "curl -s -X DELETE -H 'Authorization: Bearer ${token}' -H 'x-okapi-token: ${token}' -H 'Content-Type: application/json' '${kongURL}/entitlements?purge=true&ignoreErrors=true' --data @${uninstallPayloadFile}", returnStdout: true).trim()
        sh(script: "rm -f ${uninstallPayloadFile}", returnStdout: false)
        echo "Entitlements uninstall response for tenant ${tenantName}: ${uninstallResp}"
      }

      println "Deleting tenant: ${tenantName} (ID: ${tenantId})"
      String deleteUrl = "${kongURL}/tenants/${tenantId}?purge=true"
      sh(script: "curl -s -X DELETE -H 'Authorization: Bearer ${token}' '${deleteUrl}'", returnStdout: false)
    }
  }
  folioPrint.colored("Karate tenants cleanup completed for env: ${kongURL}", "green")
}
