import org.folio.Constants
import org.folio.far.Far
import org.folio.jenkins.PodTemplates
import org.folio.models.*
import org.folio.models.application.Application
import org.folio.models.application.ApplicationList
import org.folio.models.module.FolioModule
import org.folio.models.parameters.CreateNamespaceParameters
import org.folio.rest_v2.FolioRelease
import org.folio.rest_v2.PlatformType
import org.folio.rest_v2.eureka.Eureka
import org.folio.rest_v2.eureka.Keycloak
import org.folio.rest_v2.eureka.kong.Applications
import org.folio.rest_v2.eureka.kong.Edge
import org.folio.utilities.Logger
import org.folio.utilities.SidecarImages

import static groovy.json.JsonOutput.prettyPrint
import static groovy.json.JsonOutput.toJson

void call(CreateNamespaceParameters args) {
  PodTemplates podTemplates = new PodTemplates(this, true)
  Logger logger = new Logger(this, 'folioNamespaceCreateEureka')

  podTemplates.rancherJavaAgent() {
    try {
      stage('Ini') {
        folioCommon.updateBuildName("#${args.clusterName}-${args.namespaceName}.${env.BUILD_ID}")
        folioCommon.updateBuildDescription("Branch: ${args.platformBranch}\nConfig: ${args.configType}")
      }

      stage('Checkout') {
        checkout(scmGit(
          branches: [[name: "*/${folioTools.getPipelineBranch()}"]],
          extensions: [cloneOption(depth: 10, noTags: true, reference: '', shallow: true)],
          userRemoteConfigs: [[credentialsId: Constants.PRIVATE_GITHUB_CREDENTIALS_ID,
                               url          : "${Constants.FOLIO_GITHUB_URL}/pipelines-shared-library.git"]]))
      }

      logger.info("Create operation parameters:\n${prettyPrint(toJson(args))}")

      Map platformDescriptor = folioDefault.getPlatformDescriptor(args.platformBranch)
      List<Map<String, String>> allPlatformApps = folioDefault.getAllPlatformApps(args.platformBranch, platformDescriptor)

      List<Map<String, String>> selectedApps = args.applications.collect { appName ->
        Map<String, String> appEntry = allPlatformApps.find { it.name == appName } as Map<String, String>
        if (!appEntry) {
          throw new Exception("Application '${appName}' not found in platform-descriptor.json")
        }
        appEntry
      }

      List<List<Map<String, String>>> partitioned = selectedApps.split { (it.version as String).startsWith('#') }
      List<Map<String, String>> branchApps = partitioned[0]
      List<Map<String, String>> farApps = partitioned[1]

      Far far = new Far(this)
      ApplicationList apps = far.getApplicationsByIds(farApps.collect { "${it.name}-${it.version}" as String })

      branchApps.each { appEntry ->
        String branch = (appEntry.version as String).substring(1)
        Map descriptor = folioDefault.getAppDescriptorFromBranch(appEntry.name as String, branch)
        apps.add(new Application().withDescriptor(descriptor))
        logger.info("Resolved application '${appEntry.name}' from GitHub branch '${branch}'")
      }

      FolioInstallJson appModules = apps.getInstallJson()

      platformDescriptor['eureka-components']?.each { component ->
        appModules.addModule("${component['name']}-${component['version']}", 'enable')
      }
      logger.info("Added ${platformDescriptor['eureka-components']?.size() ?: 0} eureka-components to installJson")

      if (args.scNative) {
        // The platform descriptor pins the sidecar line for this platform branch (e.g. 4.1.x on snapshot).
        // Only a native image from that line is acceptable: the newest push in the shared ECR repo may belong to
        // another release line (a 3.0.x image needs MOD_USERS_KEYCLOAK_URL and breaks permission lookups otherwise).
        String pinnedScVersion = appModules.getModuleByName('folio-module-sidecar')?.getVersion()
        List<String> scTagPrefixes = SidecarImages.tagPrefixes(pinnedScVersion)
        if (!scTagPrefixes) {
          logger.warning("Platform descriptor does not pin a parsable folio-module-sidecar version ('${pinnedScVersion}'). " +
            "Falling back to the newest native image in ECR regardless of its version line")
        }

        String tag = awscli.listEcrImages(Constants.AWS_REGION, 'folio-module-sidecar', scTagPrefixes)
        if (!tag) {
          logger.error("No native folio-module-sidecar image found in ECR for the line pinned by platform branch " +
            "'${args.platformBranch}' (${pinnedScVersion}, accepted tag prefixes: ${scTagPrefixes ?: 'any'}). " +
            "Build a native sidecar image for that line or run with SC_NATIVE=false")
        }
        logger.info("Previously built SC image is 'CUSTOM/NATIVE'. Using it for Eureka env.\n" +
          "Descriptor pin: ${pinnedScVersion}, accepted tag prefixes: ${scTagPrefixes ?: 'any'}\nImage tag: ${tag}")
        appModules.removeModuleByName('folio-module-sidecar')
        appModules.addModule("folio-module-sidecar-${tag}", 'enable')
      }

      String keycloakVersion = appModules.getKeycloakModule()?.getVersion()
      // Gateway selection comes from the GATEWAY_TYPE Jenkins parameter (args.useApisix).
      // folio-kong stays the default; folio-apisix is opt-in.
      boolean useApisix = args.useApisix
      String gatewayType = useApisix ? 'apisix' : 'kong'
      // Only the selected gateway is deployed: the platform descriptor declares both once
      // folio-apisix is part of eureka-components, so drop the other one from the install set.
      String excludedGateway = useApisix ? 'folio-kong' : 'folio-apisix'
      appModules.removeModuleByName(excludedGateway)
      String apisixVersion = appModules.getApisixModule()?.getVersion() ?: 'latest'
      String kongVersion = appModules.getKongModule()?.getVersion() ?: 'latest'
      if (useApisix) {
        logger.info("Using APISIX gateway version: ${apisixVersion}, Keycloak version: ${keycloakVersion}")
      } else {
        logger.info("Using Kong version: ${kongVersion}, Keycloak version: ${keycloakVersion}")
      }

      def defaultTenantId = args.dataset ? 'fs09000000' : 'diku'
      boolean isRelease = (args.releaseType != null && args.releaseType != FolioRelease.SNAPSHOT)
      String commitHash = common.getLastCommitHash('platform-lsp', args.platformBranch)

      List<Map<String, String>> installJson = appModules.getInstallJson()

      writeJSON(file: 'used-install.json', json: installJson, pretty: 4)
      archiveArtifacts 'used-install.json'

      EurekaNamespace namespace = new EurekaNamespace(args.clusterName, args.namespaceName)
        .withGatewayType(gatewayType)
      //Set terraform configuration
      TerraformConfig tfConfig = new TerraformConfig('terraform/rancher/project')
        .withWorkspace("${args.clusterName}-${args.namespaceName}")

      tfConfig.addVar('rancher_cluster_name', args.clusterName)
      tfConfig.addVar('rancher_project_name', args.namespaceName)
      tfConfig.addVar('pg_password', Constants.PG_ROOT_DEFAULT_PASSWORD)
      tfConfig.addVar('pgadmin_password', Constants.PGADMIN_DEFAULT_PASSWORD)
      tfConfig.addVar('pg_embedded', args.pgType == 'built-in')
      tfConfig.addVar('kafka_shared', args.kafkaType != 'built-in')
      tfConfig.addVar('opensearch_shared', args.opensearchType != 'built-in')
      tfConfig.addVar('s3_embedded', args.s3Type == 'built-in')
      tfConfig.addVar('pgadmin4', 'true')
      tfConfig.addVar('enable_rw_split', args.rwSplit)
      tfConfig.addVar('pg_ldp_user_password', Constants.PG_LDP_DEFAULT_PASSWORD)
      tfConfig.addVar('github_team_ids', folioTools.getGitHubTeamsIds("${Constants.ENVS_MEMBERS_LIST[args.namespaceName]},${args.members}").collect { "\"${it}\"" })
      tfConfig.addVar('pg_version', args.pgVersion)
      tfConfig.addVar('eureka', args.platform == PlatformType.EUREKA)
      tfConfig.addVar('use_apisix', useApisix)
      tfConfig.addVar('apisix_version', apisixVersion)
      tfConfig.addVar('kong_version', kongVersion)
      tfConfig.addVar('keycloak_version', keycloakVersion)
      tfConfig.addVar('setup_type', args.type)
      if (args.dataset) {
        tfConfig.addVar('pg_rds_snapshot_name', args.dbBackupName ?: Constants.BUGFEST_SNAPSHOT_NAME)
        tfConfig.addVar('pg_dbname', Constants.BUGFEST_SNAPSHOT_DBNAME)
        tfConfig.addVar('pg_instance_type', 'db.r6g.xlarge')
      }

      stage('[Approve REQUIRED]') {
        if (args.pgType == 'aws') {
          folioCommon.kitfoxApproval()
        }
      }

      stage('[Terraform] Provision') {
        switch (args.type) {
          case 'full':
            folioTerraformFlow.manageNamespace('apply', tfConfig)
            break
          case 'terraform':
            folioTerraformFlow.manageNamespace('apply', tfConfig)
            currentBuild.result = 'ABORTED'
            currentBuild.description = 'Terraform refresh complete'
            break
          case 'update':
            logger.info("Skip [Terraform] Provision stage")
            break
        }
      }

      if (args.type == 'terraform') {
        return
      }

      if (args.greenmail) {
        stage('[Helm] Deploy greenmail') {
          folioHelm.withKubeConfig(namespace.getClusterName()) {
            folioHelmFlow.deployGreenmail(namespace.getNamespaceName())
          }
        }
      }

      if (args.mockServer) {
        stage('[Helm] Deploy mock-server') {
          folioHelm.withKubeConfig(namespace.getClusterName()) {
            folioHelmFlow.deployMockServer(namespace)
          }
        }
      }

      if (args.namespaceOnly) {
        return
      }

      TenantUi tenantUi = new TenantUi("${namespace.getClusterName()}-${namespace.getNamespaceName()}",
        commitHash, args.platformBranch)
      tenantUi.setKongDomain(namespace.getGatewayDomain())
      tenantUi.setKeycloakDomain(namespace.getDomains()['keycloak'])

      EurekaRequestParams installRequestParams = new EurekaRequestParams()
        .withIgnoreErrors(true)
        .withAsync(true)
        .doLoadReference(args.loadReference)
        .doLoadSample(args.loadSample) as EurekaRequestParams

      // Prepare separate params for each consortia group to avoid duplicate centralTenantId | SIMPLE SOLUTION
      def consortiaParams1 = installRequestParams.clone()
      def consortiaParams2 = installRequestParams.clone()

      namespace.setIsConsortiaSingleUi(args.isConsortiaSingleUi)
      namespace.withSuperTenantAdminUser()
        .withOkapiVersion(args.okapiVersion)
        .withDefaultTenant(defaultTenantId)
        .withDeploymentConfigType(args.configType)

      namespace.setEnableSplitFiles(args.splitFiles)
      namespace.setEnableRwSplit(args.rwSplit)
      namespace.setEnableRtr(args.rtr)
      namespace.setEnableECS_CCL(args.ecsCCL)
      namespace.setConfigExtensions(args.configExtensions ?: [])
      namespace.addDeploymentConfig(folioTools.getPipelineBranch())

      namespace.addTenant(
        folioDefault.tenants()[namespace.getDefaultTenantId()]
          .convertTo(EurekaTenant.class)
          .withInstallJson(installJson)
          .withIndex(new Index('instance', true, true))
          .withIndex(new Index('authority', true, false))
          .withIndex(new Index('location', true, false))
          .withInstallRequestParams(installRequestParams.clone())
          .withTenantUi(tenantUi.clone())
      )

      if (args.dataset) {
        List nonECS = ['fs09000002', 'fs09000003']
        nonECS.each { tenantId ->
          namespace.addTenant(
            folioDefault.tenants()[tenantId]
              .convertTo(EurekaTenant.class)
              .withInstallJson(installJson)
              .withIndex(new Index('instance', true, true))
              .withIndex(new Index('authority', true, false))
              .withIndex(new Index('location', true, false))
              .withInstallRequestParams(installRequestParams.clone())
              .withTenantUi(tenantUi.clone())
          )
        }
      }

      if (args.consortia) {
        namespace.setEnableConsortia(true, isRelease)

        Map defaultConsortiaTenants = args.dataset ?
          folioDefault.tenants([], installRequestParams).findAll { it.value.getTenantId().startsWith('cs00000int') } :
          folioDefault.consortiaTenants([], consortiaParams1 as InstallRequestParams)

        if (args.consortiaExtra) {
          defaultConsortiaTenants.putAll(folioDefault.consortiaTenantsExtra([], consortiaParams2 as InstallRequestParams))
        }


        DTO.convertMapTo(defaultConsortiaTenants, EurekaTenantConsortia.class)
          .values()
          .each { tenant ->
            tenant.withInstallJson(installJson)
              .withSecureTenant(args.hasSecureTenant && args.secureTenantId == tenant.getTenantId())

            if (tenant.getIsCentralConsortiaTenant()) {
              TenantUi centralTenantUi = tenantUi.clone()
              centralTenantUi.setIsConsortia(true)
              centralTenantUi.setIsConsortiaSingleUi(args.isConsortiaSingleUi)
              tenant.withTenantUi(centralTenantUi)
            } else if (tenant.indexes.isEmpty()) {
              // Reindex matrix for consortium members: authority and location are rebuilt in place
              // (recreateIndex=false), because member records are stored in the central tenant's
              // OpenSearch indices and those indices must not be dropped. Instance records are
              // reindexed from the central tenant only.
              tenant.withIndex(new Index('authority', false, false))
              tenant.withIndex(new Index('location', false, false))
            }

            namespace.addTenant(tenant)
          }
      }

      if (ldpSettings.isReportingEnabled(namespace.getModules())) {
        LdpConfig reportingLdpConfig = ldpSettings.metadbConfig()
        if (reportingLdpConfig) {
          namespace.getTenants().values().each { tenant -> tenant.getOkapiConfig().withLdp(reportingLdpConfig) }
          logger.info("Reporting database configuration will be applied to ${namespace.getTenants().size()} tenant(s)")
        }
      }

      //In case update environment or reindex skip is requested, the reindex is not needed
      if (args.type == 'update' || args.skipReindex)
        namespace.getTenants().values().each { tenant -> tenant.indexes.clear() }

      // TODO: Move this part to one of Eureka classes later. | DO NOT REMOVE | FIX FOR DNS PROPAGATION ISSUE!!!
      timeout(time: 25, unit: 'MINUTES') {
        def check = ''

        while (check == '') {
          try {
            check = sh(script: "curl --fail --silent https://${namespace.generateDomain('keycloak')}/admin/master/console/", returnStdout: true).trim()
            return check
          } catch (ignored) {
            logger.debug("DNS record: ${namespace.generateDomain('keycloak')} still not propagated!")
            sleep time: 5, unit: "SECONDS"
          }
        }
      }

      //Don't move from here because it increases Keycloak TTL before mgr modules to be deployed
      Eureka eureka = new Eureka(this, namespace.getGatewayDomain(), namespace.generateDomain('keycloak'))
      Boolean check = false
      timeout(time: 15, unit: 'MINUTES') {
        while (!check) {
          try {
            eureka.defineKeycloakTTL()
            check = true
          } catch (Exception e) {
            logger.warning("Keycloak TTL increase failed: ${e.getMessage()}")
            new Keycloak(this, namespace.generateDomain('keycloak')).fixAuth403error(namespace.getClusterName(), namespace.getNamespaceName())
            sleep time: 5, unit: 'SECONDS'
            check = false
          }
        }
      }

      stage('[Helm] Deploy mgr-*') {
        folioHelm.withKubeConfig(namespace.getClusterName()) {
          folioHelm.deployFolioModulesParallel(namespace, namespace.getModules().getMgrModules())

          //Check availability of the mgr-applications /applications endpoint to ensure the module up and running
          int counter = 0
          retry(10) {
            sleep time: (counter == 0 ? 0 : 30), unit: 'SECONDS'
            counter++

            Applications.get(eureka.kong).getRegisteredApplications()
          }
          if (args.type == 'update') {
//            List sql_cmd = ['DELETE FROM public.module', 'DELETE FROM public.entitlement',
//                            'DELETE FROM public.entitlement_module', 'DELETE FROM public.application',
//                            'DELETE FROM public.application_flow']
//            String pod = sh(script: "kubectl get pod -l 'app.kubernetes.io/name=pgadmin4' -o=name -n ${namespace.getNamespaceName()}", returnStdout: true).trim()
//            sql_cmd.each { sh(script: "kubectl exec ${pod} --namespace ${namespace.getNamespaceName()} -- /usr/local/pgsql-16/psql -c '${it}'", returnStdout: true) }
            logger.info("TESTING: This for the ticket RANCHER-2656. DO NOT remove commented lines, even if testing is complete.")
          }
        }
      }

      stage('[Rest] Preinstall') {
        int counter = 0
        retry(5) {
          sleep time: (counter == 0 ? 0 : 30), unit: 'SECONDS'
          counter++
          eureka.registerApplications(apps)

          namespace.getTenants().values().each { tenant ->
            tenant.assignApplications(apps)

            if (tenant.tenantUi) {
              if (!tenant.tenantUi.getIsConsortia()) {
                tenant.tenantUi.removeUIComponents.add(new FolioModule().loadModuleDetails('folio_consortia-settings-0.0.0'))
                logger.info("Removed 'folio_consortia-settings' module from tenant ${tenant.getTenantId()} because it's not a consortia tenant")
              }

              ApplicationList linkedDataApp = apps.byName('app-linked-data')

              if (linkedDataApp.size() == 0) {
                tenant.tenantUi.removeUIComponents.add(new FolioModule().loadModuleDetails('folio_ld-folio-wrapper-0.0.0'))
                logger.info("Removed 'folio_ld-folio-wrapper' module from tenant ${tenant.getTenantId()} because 'app-linked-data' is not included in the installation")
              }
            }

            tenant.enableFolioExtensions(this, [])
          }

          namespace.withApplications(apps)

          eureka.registerModulesFlow(namespace.applications.getInstallJson())
        }
      }

      stage('[Helm] Deploy modules') {
        folioHelm.withKubeConfig(namespace.getClusterName()) {
          logger.info(namespace.getModules().getBackendModules())

          folioHelm.deployFolioModulesParallel(namespace, namespace.getModules().getBackendModules())
          folioHelm.checkDeploymentsRunning(namespace.getNamespaceName(), namespace.getModules().getBackendModules())
        }
      }

      stage('[Helm] Deploy edge') {
        folioHelm.withKubeConfig(namespace.getClusterName()) {
          folioEdge.renderEphemeralPropertiesEureka(namespace)
          namespace.getModules().getEdgeModules().each { module ->
            kubectl.createConfigMap("${module.name}-ephemeral-properties", namespace.getNamespaceName(), "./${module.name}-ephemeral-properties")
          }
          if (namespace.getNamespaceName() == 'sprint') {
            sh "helm uninstall edge-users --namespace ${namespace.getNamespaceName()} || true"
            sleep time: 10, unit: 'SECONDS'
          }
          folioHelm.deployFolioModulesParallel(namespace, namespace.getModules().getEdgeModules())
          folioHelm.checkDeploymentsRunning(namespace.getNamespaceName(), namespace.getModules().getEdgeModules())

        }
      }

      stage('[Rest] Initialize') {
        if (args.dataset) { // Prepare for large dataset reindex
          folioHelm.withKubeConfig(namespace.getClusterName()) {

            kubectl.setKubernetesResourceCount('deployment', 'mod-inventory-storage', namespace.getNamespaceName(), '4')
            sleep(time: 10, unit: 'SECONDS')
            kubectl.setKubernetesResourceCount('deployment', 'mod-search', namespace.getNamespaceName(), '4')

            folioHelm.checkDeploymentsRunning(namespace.getNamespaceName(), namespace.getModules().getBackendModules())
          }
        }
        int counter = 0
        retry(15) {
          sleep time: (counter == 0 ? 0 : 1), unit: 'MINUTES'
          counter++
          logger.info("Initialize: retry attempt ${counter} of 15")

          eureka.initializeFromScratch(
            namespace.getTenants()
            , namespace.getClusterName()
            , namespace.getNamespaceName()
            , namespace.getEnableConsortia()
            , args.initParams
          )
        }
      }

      stage('[Rest] Configure edge') {
        retry(5) {
          new Edge(this, "${namespace.getGatewayDomain()}", "${namespace.generateDomain('keycloak')}").createEurekaUsers(namespace)
        }
      }

      if (args.uiBuild) {
        stage('Build and deploy UI') {
          Map branches = [:]
          namespace.getTenants().each { tenantId, tenant ->
            if (tenant.getTenantUi()) {
              branches[tenantId] = {
                println("Is Consortia: ${tenant.getTenantUi().getIsConsortia()}")
                println("ECS CCL enabled: ${args.ecsCCL}")
                boolean isEcsBff = tenant.getTenantUi().getIsConsortia() && args.ecsCCL
                println("Is ECS BFF: ${isEcsBff}")
                folioUI.buildAndDeploy(namespace, tenant, isEcsBff)
              }
            }
          }
          parallel branches
        }
      }

      //TODO: Add adequate slack notification https://folio-org.atlassian.net/browse/RANCHER-1892
      stage('[Notify] Eureka') {
        if (args.dataset) {
          logger.warning("SUCCESS: Eureka ${args.clusterName}-${args.namespaceName} env successfully built!!!")
          slackSend(color: 'good', message: args.clusterName + "-" + args.namespaceName + (args.type == 'update' ? " env successfully updated\n" : " env successfully built\n") +
            "1. https://${namespace.generateDomain('fs09000000')} creds: folio:folio\n" +
            "2. https://${namespace.generateDomain('fs09000002')} creds: folio-plus:Folio-plus1\n" +
            "3. https://${namespace.generateDomain('fs09000003')} creds: folio-aqa:Folio-aqa1\n" +
            "4. https://${namespace.generateDomain('cs00000int')} creds: ECSAdmin:admin\n" +
            (args.type == 'full' ? "Re-indexing large datasets may take up to 8-12 hours to complete. Track status on https://reindex-checker.ci.folio.org" : ""),
            channel: '#eureka-sprint-testing')
        } else {
          slackSend(color: 'good', message: args.clusterName + "-" + args.namespaceName + " env successfully built\n" +
            "1. https://${namespace.generateDomain('diku')}\n" +
            "2. https://${namespace.generateDomain('consortium')}\n" +
            (args.consortiaExtra ? "3. https://${namespace.generateDomain('consortium2')}" : ''),
            channel: Constants.SLACK_CHANNEL)
        }
      }

//    stage('Deploy ldp') {
//      folioHelm.withKubeConfig(namespace.getClusterName()) {
//        folioHelmFlow.deployLdp(namespace)
//      }
//    }

    } catch (Exception e) {
      currentBuild.description = e.getMessage()
      currentBuild.result = 'FAILURE'
      //TODO: Add adequate slack notification https://folio-org.atlassian.net/browse/RANCHER-1892
      slackSend(color: 'danger', message: args.clusterName + "-" + args.namespaceName + " env build failed...\n" + "Console output: ${env.BUILD_URL}", channel: args.dataset ? '#eureka-sprint-testing' : Constants.SLACK_CHANNEL)
      logger.error(e)
    }
  }

}
