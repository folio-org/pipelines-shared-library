package org.folio.rest_v2.eureka

import hudson.util.Secret
import org.folio.Constants
import org.folio.models.*
import org.folio.models.application.Application
import org.folio.models.application.ApplicationList
import org.folio.models.module.EurekaModule
import org.folio.models.module.FolioModule
import org.folio.models.module.ModuleType
import org.folio.models.parameters.InitializeFromScratchParameters
import org.folio.rest_v2.EntitlementApproach
import org.folio.rest_v2.eureka.kong.*

class Eureka extends Base {

  Kong kong

  Eureka(def context, String kongUrl, String keycloakUrl, boolean debug = false) {
    this(new Kong(context, kongUrl, keycloakUrl, debug))
  }

  Eureka(Kong kong) {
    super(kong.context, kong.getDebug())

    this.kong = kong
  }

  Eureka defineKeycloakTTL(int ttl = 600) {
    kong.keycloak.defineTTL("master", ttl)

    return this
  }

  Eureka createTenantFlow(EurekaTenant tenant, String cluster, String namespace,
                          InitializeFromScratchParameters params) {
    // createTenant is expected to be idempotent: returns the existing tenant if already created
    EurekaTenant createdTenant = Tenants.get(kong).createTenant(tenant)

    tenant.withUUID(createdTenant.getUuid())
      .withClientSecret(
        retrieveTenantClientSecretFromAWSSSM(
          getTenantClientAWSSecretStoragePath("${cluster}-${namespace}", tenant)
        ))
      .withUserClientSecret(
        retrieveTenantClientSecretFromAWSSSM(
          getTenantUserClientAWSSecretStoragePath("${cluster}-${namespace}", tenant)
        ))

    kong.keycloak.defineTTL(tenant.tenantId, 600)

    if (params.entitlementApproach == EntitlementApproach.CREATE) {
      ApplicationList entitledApps = Tenants.get(kong).getEnabledApplications(tenant)
      Tenants.get(kong).enableApplications(
        tenant,
        tenant.applications
          .findAll { app -> !entitledApps.any { it.name == app.name } }
          .collect { it.id }
      )
    } else {
      Tenants.get(kong).enableDesiredApplications(
        tenant,
        tenant.applications.collect { it.id }
      )
    }

    context.folioTools.stsKafkaLag(cluster, namespace, tenant.tenantId, tenant.getModules()?.getModuleByName('mod-roles-keycloak')?.version)

    //create tenant admin user
    createUserFlow(tenant, tenant.adminUser
      , new Role(name: "adminRole", desc: "Admin role")
      , Permissions.get(kong).getCapabilitiesId(tenant)
      , Permissions.get(kong).getCapabilitySetsId(tenant)
      , params.migrate)

    configureTenant(tenant, params)

    tenant.initialized = true
    return this
  }

  Eureka configureTenant(EurekaTenant tenant, InitializeFromScratchParameters params) {
    Configurations configs = Configurations.get(kong)
    configs.setSmtp(tenant)
      .setResetPasswordLink(tenant)

    if (params.setBaseUrl) {
      configs.setBaseUrl(tenant)
    }

    if (tenant.getModules().getModuleByName('mod-copycat'))
      configs.setWorldcat(tenant)

    if (tenant.getModules().getModuleByName('mod-kb-ebsco-java'))
      configs.setRmapiConfig(tenant)

    if (isReportingEnabled(tenant))
      configs.setLdpDbSettings(tenant)

    return this
  }

  /**
   * Checks whether the Reporting app (mod-reporting or its predecessor mod-ldp) is part of the tenant modules.
   *
   * @param tenant Tenant to inspect.
   * @return true when the Reporting backend module is enabled for the tenant.
   */
  private static boolean isReportingEnabled(EurekaTenant tenant) {
    return Constants.REPORTING_MODULES.any { moduleName -> tenant.getModules()?.getModuleByName(moduleName) }
  }

  /**
   * Retrieve Client Secret for the Tenant from AWS SSM parameter
   * @param EurekaTenant object
   * @return client secret as Secret object
   */
  Secret retrieveTenantClientSecretFromAWSSSM(String secretStoragePathName) {
    context.awscli.withAwsClient {
      return Secret.fromString(
        context.awscli.getSsmParameterValue(Constants.AWS_REGION, secretStoragePathName, true) as String
      )
    }
  }

  Eureka createUserFlow(EurekaTenant tenant, User user, Role role, List<String> permissions, List<String> permissionSets, boolean migrate = false) {
    if (migrate) {
      Users.get(kong).invokeUsersMigration(tenant)
      UserGroups.get(kong).invokeGroupsMigration(tenant)
    }

    user.patronGroup.setUuid(
      UserGroups.get(kong)
        .createUserGroup(tenant, user.patronGroup)
        .getUuid()
    )

    user.setUuid(
      Users.get(kong)
        .createUser(tenant, user)
        .getUuid()
    )

    Users.get(kong).setUpdatePassword(tenant, user)

    role.setUuid(
      Permissions.get(kong)
        .createRole(tenant, role)
        .getUuid()
    )

    Permissions.get(kong).assignCapabilitiesToRole(
            tenant
            , role
            , permissions - Permissions.get(kong).getRoleCapabilitiesId(tenant, role)
    ).assignCapabilitySetsToRole(
            tenant
            , role
            , permissionSets - Permissions.get(kong).getRoleCapabilitySetsId(tenant, role)
    ).assignRolesToUser(tenant, user, [role])

    Users.get(kong).getAndAssignSPs(tenant, user)

    return this
  }

  ApplicationList generateApplications(Map<String, String> appNames, FolioInstallJson modules) {
    ApplicationList apps = []

    appNames.each { appName, appBranch ->
      apps.add(
        new Application()
          .withDescriptor(context.folioEurekaAppGenerator.generateFromRepository(appName, modules, appBranch, getDebug()) as Map)
      )
    }

    return apps
  }

  ApplicationList registerApplications(ApplicationList apps) {
    return apps.each {app -> Applications.get(kong).registerApplication(app.descriptor) }
  }

  Eureka registerModulesFlow(FolioInstallJson<? extends FolioModule> modules) {
    List<EurekaModule> alreadyRegistered = Applications.get(kong).getRegisteredModules()

    Applications.get(kong).registerModules(
      ((modules.getBackendModules() + modules.getEdgeModules()) as List<EurekaModule>)
        .findAll{
          // Exclude already registered modules to avoid error
          !alreadyRegistered.any{registered -> registered.getId() == it.getId() }
        }
    )

    return this
  }

  List<String> getApplicationModuleIds(Map<String, String> apps = null) {
    List<String> modules = []
    apps?.values()?.each { appId ->
      Applications.get(kong).getRegisteredApplicationDescriptors(appId).modules.each { module ->
        if (!modules.contains(module.id))
          modules.add(module.id)
      }
    }

    return modules.unique()
  }

  /**
   * Sets up multiple consortia with the given tenants.
   *
   * @param consortiaTenants A list of consortia tenants (may include multiple central tenants).
   */
  Eureka setUpConsortiaFlow(List<EurekaTenantConsortia> consortiaTenants) {
    // Find all central tenants
    List<EurekaTenantConsortia> centralConsortiaTenants =
      consortiaTenants.findAll { it.isCentralConsortiaTenant }

    centralConsortiaTenants.each { centralConsortiaTenant ->
      if (centralConsortiaTenant.consortiaInitialized) {
        logger.info("Consortia '${centralConsortiaTenant.consortiaName}' already configured, skipping.")
        return
      }

      if (!centralConsortiaTenant.centralTenantProvisionedInConsortia) {
        // Create consortia for each central tenant
        Consortia.get(kong).createConsortia(centralConsortiaTenant)

        Consortia.get(kong)
          .addCentralConsortiaTenant(centralConsortiaTenant)
          .checkConsortiaStatus(centralConsortiaTenant, centralConsortiaTenant)
        centralConsortiaTenant.centralTenantProvisionedInConsortia = true
      }

      // Find institutional tenants for this central tenant
      List<EurekaTenantConsortia> institutionalTenants = consortiaTenants.findAll {
        !it.isCentralConsortiaTenant && it.consortiaName == centralConsortiaTenant.consortiaName
      }

      institutionalTenants.each { institutionalTenant ->
        if (!institutionalTenant.tenantAddedToConsortia) {
          Consortia.get(kong)
            .addConsortiaTenant(centralConsortiaTenant, institutionalTenant)
            .checkConsortiaStatus(centralConsortiaTenant, institutionalTenant)
          institutionalTenant.tenantAddedToConsortia = true
        }
      }

      institutionalTenants.each { institutionalTenant ->
        if (!institutionalTenant.shadowAdminConfigured) {
          Consortia.get(kong)
            .addRoleToShadowAdminUser(centralConsortiaTenant, institutionalTenant, true)
          institutionalTenant.shadowAdminConfigured = true
        }
      }

      centralConsortiaTenant.consortiaInitialized = true
    }

    return this
  }

  private Eureka applyConsortiaHridSettingsFlow(Map<String, EurekaTenant> tenants) {
    tenants.each { tenantId, tenant ->
      logger.debug("HRID settings flow: evaluating tenant key='${tenantId}', tenantId='${tenant.getTenantId()}'")
      if (!(tenant instanceof EurekaTenantConsortia)) {
        logger.debug("HRID settings flow: skip tenant '${tenant.getTenantId()}' because it is not consortia tenant")
        return
      }

      Map<String, String> prefixes = getConsortiaHridPrefixes(tenant.getTenantId())
      if (!prefixes) {
        logger.debug("HRID settings flow: skip tenant '${tenant.getTenantId()}' because prefixes are not configured")
        return
      }

      Map<String, String> headers = kong.getTenantHttpHeaders(tenant, true)
      String hridSettingsUrl = kong.generateUrl("/hrid-settings-storage/hrid-settings")
      Map payload = [
        instances                 : [
          prefix       : prefixes.instance,
          startNumber  : 1,
          currentNumber: 0
        ],
        holdings                  : [
          prefix       : prefixes.holdings,
          startNumber  : 1,
          currentNumber: 0
        ],
        items                     : [
          prefix       : prefixes.items,
          startNumber  : 1,
          currentNumber: 0
        ],
        commonRetainLeadingZeroes: true
      ]

      logger.debug("HRID settings flow: sending PUT ${hridSettingsUrl} for tenant '${tenant.getTenantId()}' with payload ${payload}")
      def response = restClient.put(hridSettingsUrl, payload, headers, [204])
      logger.debug("HRID settings flow: PUT result for tenant '${tenant.getTenantId()}', status=${response.responseCode}")
      logger.info("Applied HRID prefixes for tenant ${tenant.getTenantId()} -> ${prefixes}")
    }

    return this
  }

  private static Map<String, String> getConsortiaHridPrefixes(String tenantId) {
    switch (tenantId) {
      case 'consortium':
        return [instance: 'cein', holdings: 'ceho', items: 'ceit']
      case 'university':
        return [instance: 'unin', holdings: 'unho', items: 'unit']
      case 'college':
        return [instance: 'coin', holdings: 'coho', items: 'coit']
      case 'consortium2':
        return [instance: 'c2in', holdings: 'c2ho', items: 'c2it']
      case 'university2':
        return [instance: 'u2in', holdings: 'u2ho', items: 'u2it']
      case 'college2':
        return [instance: 'co2i', holdings: 'co2h', items: 'co2t']
      default:
        return [:]
    }
  }

  Eureka initializeFromScratch(Map<String, EurekaTenant> tenants, String cluster, String namespace,
                               boolean enableConsortia, InitializeFromScratchParameters params) {
    tenants.each { tenantId, tenant ->
      if (tenant.initialized) {
        logger.info("Tenant '${tenantId}' already initialized, skipping.")
        return
      }
      createTenantFlow(tenant, cluster, namespace, params)
    }

    if (enableConsortia) {
      setUpConsortiaFlow(
        tenants.values().findAll {
          it instanceof EurekaTenantConsortia
        } as List<EurekaTenantConsortia>
      )
      applyConsortiaHridSettingsFlow(tenants)
    }

    tenants.each { tenantId, tenant ->
      if (tenant.indexed) {
        logger.info("Tenant '${tenantId}' indexes already run, skipping.")
        return
      }
      if (tenant.indexes) {
        tenant.indexes.each { index ->
          logger.info("Tenant '${tenantId}' reindex plan: ${index.getType()}(recreateIndex=${index.getRecreate()})")
          Indexes.get(kong).runIndexFlow(tenant, index)
        }
        tenant.indexed = true
      }
    }

    return this
  }

  /**
   * Get existed tenants.
   * @return Map of EurekaTenant objects.
   */
  Map<String, EurekaTenant> getExistedTenantsFlow(String namespace) {
    Set<String> defaultTenantNames = context.folioDefault.getDefaultTenantNames()

    List<EurekaTenant> tenants = Tenants.get(kong).getTenants()
    List<String> skippedTenants = tenants
      .findAll { !defaultTenantNames.contains(it.tenantId) }
      .collect { it.tenantId }

    if (skippedTenants) {
      logger.info("Skipping non-standard tenants not listed in the defaults library: ${skippedTenants}")
    }

    return tenants
      .findAll { defaultTenantNames.contains(it.tenantId) }
      .collectEntries {
      tenant ->
        tenant
          .withClientSecret(
            retrieveTenantClientSecretFromAWSSSM(
              getTenantClientAWSSecretStoragePath(namespace, tenant)
            ))
          .withUserClientSecret(
            retrieveTenantClientSecretFromAWSSSM(
              getTenantUserClientAWSSecretStoragePath(namespace, tenant)
            ))
          .withApplications(Tenants.get(kong).getEnabledApplicationOnTenant(tenant, true))

        TenantConsortiaConfiguration consortiaConfig = Consortia.get(kong).getTenantConsortiaConfiguration(tenant)

        if(consortiaConfig){
          EurekaTenantConsortia consortiaTenant = tenant.convertTo(EurekaTenantConsortia.class)
          consortiaTenant.setIsCentralConsortiaTenant(consortiaConfig.centralTenantId == tenant.getTenantId())

          return [consortiaTenant.tenantName, consortiaTenant]
        }else {
          return [tenant.tenantName, tenant]
        }
    }
  }

  /**
   * Get existed tenants for a specific module.
   * @param namespace Namespace of the module.
   * @param moduleName Name of the module.
   * @return Map of EurekaTenant objects.
   */
  Map<String, EurekaTenant> getExistedTenantsForModule(String namespace, String moduleName) {
    return getExistedTenantsFlow(namespace).findAll {tenantName, tenant ->
      tenant.withApplications(tenant.applications.byModuleName(moduleName))
      return tenant.applications.size() > 0
    }
  }

  /**
   * Update Application Descriptor Flow.
   * @param applications Map of enabled applications in namespace.
   * @param modules EurekaModules object.
   * @param module EurekaModule object.
   * @return Map<AppName, AppID> of updated applications.
   */
  //TODO: Switch to the ApplicationList return type
  Map<String, String> updateAppDescriptorFlow(ApplicationList applications, EurekaModule module) {
    ApplicationList appWithDescriptors = new ApplicationList()

    applications.each { app ->
      appWithDescriptors.add(
        new Application()
          .withDescriptor(Applications.get(kong).getRegisteredApplicationDescriptors(app.id, true) as Map)
      )
    }

    Map<String, String> updatedAppInfoMap = [:]

    appWithDescriptors.each { app ->
      String newModuleId = "${module.name}-${module.version}"
      long baseBuildNumber = app.build ? app.build.toLong() : 0L

      Map updatedAppDescriptor = null
      String updatedAppId = null

      // A previously failed run can leave an application descriptor registered under the same
      // id while tenants remain entitled to the previous version. Registering over it is
      // rejected with 409 and the stale descriptor does not reference the new module version,
      // which makes the following module discovery fail with 404 EntityNotFoundException.
      // Verify the existing descriptor and replace it when it is stale.
      for (int attempt = 1; attempt <= 3; attempt++) {
        updatedAppDescriptor = getUpdatedApplicationDescriptor(
          Applications.get(kong).getRegisteredApplicationDescriptors(app.id, true) as Map,
          module, (baseBuildNumber + attempt).toString())
        updatedAppId = updatedAppDescriptor['id'] as String

        if (!Applications.get(kong).isApplicationRegistered(updatedAppId)) {
          break
        }

        Map existingDescriptor = Applications.get(kong).getRegisteredApplicationDescriptors(updatedAppId, true) as Map
        List existingModuleIds = ((existingDescriptor['modules'] ?: []) + (existingDescriptor['uiModules'] ?: []))
          .collect { it['id'] as String }

        if (existingModuleIds.contains(newModuleId)) {
          logger.info("Application descriptor ${updatedAppId} already exists and references module ${newModuleId}. Reusing it.")
          break
        }

        logger.warning("Application descriptor ${updatedAppId} already exists but does not reference module ${newModuleId} (stale modules: ${existingModuleIds}).")
        try {
          Applications.get(kong).deleteRegisteredApplication(updatedAppId)
          logger.info("Stale application descriptor ${updatedAppId} was removed and will be re-registered.")
          break
        } catch (deleteException) {
          logger.warning("Failed to remove stale application descriptor ${updatedAppId}: ${deleteException.message}. Trying the next build number.")
        }
      }

      Applications.get(kong).registerApplication(updatedAppDescriptor)

      updatedAppInfoMap.put(updatedAppDescriptor['name'] as String, updatedAppId)
    }

    return updatedAppInfoMap
  }

  /**
   * Get Updated Application Descriptor with new Module Version
   * @param appDescriptor Current Application Descriptor as a Map
   * @param module Module object to be updated
   * @param buildNumber Build Number for snapshot versions
   * @return Updated Application Descriptor as a Map
   */
  Map getUpdatedApplicationDescriptor(Map appDescriptor, EurekaModule module, String buildNumber = "") {
    String currentAppVersion = appDescriptor.version
    String newAppVersion

    if (currentAppVersion ==~ /^\d+\.\d+\.\d+-SNAPSHOT\.\d+$/) {
      newAppVersion = currentAppVersion.replaceFirst(/SNAPSHOT\.\d+/, "SNAPSHOT.${buildNumber}")
      logger.info("Updated snapshot application version from ${currentAppVersion} to ${newAppVersion}")
    } else if (currentAppVersion ==~ /^\d+\.\d+\.\d+$/) {
      def versionParts = currentAppVersion.tokenize('.')
      int major = versionParts[0] as int
      int minor = versionParts[1] as int
      int patch = versionParts[2] as int
      newAppVersion = "${major}.${minor}.${patch + 1}"
      logger.info("Updated release application version from ${currentAppVersion} to ${newAppVersion} (bumped patch)")
    } else {
      throw new IllegalArgumentException("Unsupported application version format: ${currentAppVersion}")
    }

    appDescriptor.version = newAppVersion
    appDescriptor.id = "${appDescriptor.name}-${newAppVersion}"

    // UI modules live under uiModules/uiModuleDescriptors; backend/edge under modules/moduleDescriptors.
    String modulesKey = module.type == ModuleType.FRONTEND ? 'uiModules' : 'modules'
    String descriptorsKey = module.type == ModuleType.FRONTEND ? 'uiModuleDescriptors' : 'moduleDescriptors'

    // Remove any URL links from previous module updates
    (appDescriptor[modulesKey] ?: []).each { it.containsKey('url') ? it.remove('url') : '' }

    // Update Application Descriptor with new Module Version
    for (item in (appDescriptor[modulesKey] ?: [])) {
      if (item['name'] == module.name) {
        /** Module ID to update */
        String staleModuleId = item['id'] // save stale module id for descriptor removal

        String newModuleId = "${module.name}-${module.version}"
        // The descriptor built by the pipeline. If present, embed it so mgr-applications never has to download it.
        Map inlineDescriptor = module.descriptor ? (module.descriptor[0] as Map) : null

        // Update Module properties
        item['id'] = newModuleId
        item['version'] = module.version
        if (!inlineDescriptor) {
          // Legacy fallback: mgr-applications downloads the descriptor by URL. The eureka-registry host is
          // decommissioned (descriptors now go to the private s3://descriptor-registry bucket), so callers
          // must set module.descriptor.
          logger.warning("No in-memory descriptor for ${newModuleId}, falling back to registry URL")
          item['url'] = "${Constants.EUREKA_REGISTRY_DESCRIPTORS_URL}${newModuleId}"
        }
        logger.info("Updated Module info:\n${item}")

        // Remove the stale descriptor, and any copy of the new one, before embedding
        // Plain loop instead of removeAll{}: the logger step must not run inside a non-CPS closure.
        List currentDescriptors = (appDescriptor[descriptorsKey] ?: []) as List
        List keptDescriptors = []
        for (descriptor in currentDescriptors) {
          if (descriptor['id'] == staleModuleId || descriptor['id'] == newModuleId) {
            logger.info("Removing module descriptor \"${descriptor['id']}\" from Updated Application Descriptor")
          } else {
            keptDescriptors.add(descriptor)
          }
        }
        if (appDescriptor.containsKey(descriptorsKey) || inlineDescriptor) {
          appDescriptor[descriptorsKey] = keptDescriptors
        }

        if (inlineDescriptor) {
          if (inlineDescriptor['id'] != newModuleId) {
            throw new IllegalStateException("Module descriptor id '${inlineDescriptor['id']}' does not match module id '${newModuleId}'")
          }
          appDescriptor[descriptorsKey].add(inlineDescriptor)
          logger.info("Embedded module descriptor \"${newModuleId}\" into ${descriptorsKey}")
        }
        break
      }
    }

    logger.info("Updated Application Descriptor with new Module Version: ${module.name}-${module.version}\n")

    return appDescriptor as Map
  }

  /**
   * Remove Stale Resources Flow.
   * @param applications Map of enabled applications in namespace.
   * @param updatedApplications Map of updated applications in namespace.
   * @param module EurekaModule object.
   */
  //TODO: Remove this method
  void removeStaleResourcesFlow(ApplicationList configuredApps, Map<String, String> updatedApplications, EurekaModule module) {
    configuredApps.each { app ->
      if (updatedApplications.containsKey(app.name))
        Applications.get(kong).deleteRegisteredApplication(app.id)
    }
  }

  /**
   * Remove Resources on Fail Flow.
   * @param updatedApplications Map of updated applications in namespace.
   * @param module EurekaModule object.
   */
  //TODO: Remove this method
  void removeResourcesOnFailFlow(Map<String, String> updatedApplications, EurekaModule module) {
    if (updatedApplications.isEmpty()) {
      logger.info("No updated applications found to remove resources.")
    } else {
      logger.info("Removing resources for failed module update...")

      updatedApplications.each { appName, appId ->
        if(Applications.get(kong).isModuleRegistered(module))
          Applications.get(kong).deleteRegisteredModule(module)

        Applications.get(kong).deleteRegisteredApplication(appId)

        logger.info("Removed resources for failed module update: ${appName}")
      }
    }
  }

  static String getTenantClientAWSSecretStoragePath(String clusterNamespace, EurekaTenant tenant) {
    return "${clusterNamespace}_${tenant.tenantId}_${tenant.clientId}"
  }

  static String getTenantUserClientAWSSecretStoragePath(String clusterNamespace, EurekaTenant tenant) {
    return "${clusterNamespace}_${tenant.tenantId}_${tenant.tenantId}${tenant.userClientIdSuffix}"
  }
}
