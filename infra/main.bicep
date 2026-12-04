// AdaManagement – ingyenes Azure infrastruktúra.
// App Service F1 (Windows) + 1 €-s budget riasztás. Az adatbázis a Neon ingyenes PostgreSQL-je (Azure-on kívül, ~1 mp ébredés).
// Telepítés (erőforráscsoport szinten):
//   az deployment group create -g <rg> -f infra/main.bicep -p infra/main.parameters.json -p dbConnectionString=... googleClientSecret=...

@description('Egyedi névelőtag (kisbetű, szám), pl. ada-szile. Ebből lesz a <prefix>.azurewebsites.net cím.')
@minLength(3)
@maxLength(20)
param namePrefix string

param location string = resourceGroup().location

@secure()
@description('A Neon PostgreSQL kapcsolati sztringje (Npgsql formátum: Host=...;Database=...;Username=...;Password=...;SSL Mode=Require).')
param dbConnectionString string

@description('Google OAuth kliens azonosító.')
param googleClientId string

@secure()
@description('Google OAuth kliens titok.')
param googleClientSecret string

@description('A belépésre jogosult Google e-mail cím.')
param allowedEmail string

@description('Budget riasztás címzettje.')
param budgetEmail string

@description('A budget kezdőnapja: egy hónap első napja, pl. 2026-11-01. Később nem módosítható.')
param budgetStartDate string

var webAppName = namePrefix
var planName = '${namePrefix}-plan'

// ---------- App Service: F1 (ingyenes) Windows ----------
// Windows, mert a Linux F1 alvás után minden induláskor letölti és elindítja a .NET konténert (~38 mp);
// Windowson az app az IIS-ben, előre telepített futtatókörnyezettel indul.

resource plan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: planName
  location: location
  kind: 'app'
  sku: {
    name: 'F1'
    tier: 'Free'
  }
  properties: {
    reserved: false // Windows
  }
}

resource web 'Microsoft.Web/sites@2023-12-01' = {
  name: webAppName
  location: location
  kind: 'app'
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      netFrameworkVersion: 'v10.0'
      metadata: [ { name: 'CURRENT_STACK', value: 'dotnet' } ]
      // F1-en csak 32 bites munkafolyamat fut: a csomag ezért win-x86-ra fordul (deploy.yml).
      use32BitWorkerProcess: true
      alwaysOn: false // F1-en nem elérhető
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      http20Enabled: true
      appSettings: [
        { name: 'ASPNETCORE_ENVIRONMENT', value: 'Production' }
        { name: 'ASPNETCORE_FORWARDEDHEADERS_ENABLED', value: 'true' }
        // Csomagból futtatás: gyorsabb hideg indulás (az app egy zipként csatolódik fel).
        { name: 'WEBSITE_RUN_FROM_PACKAGE', value: '1' }
        { name: 'Auth__Google__ClientId', value: googleClientId }
        { name: 'Auth__Google__ClientSecret', value: googleClientSecret }
        { name: 'Auth__AllowedEmails__0', value: allowedEmail }
      ]
      connectionStrings: [
        {
          name: 'Default'
          type: 'PostgreSQL'
          connectionString: dbConnectionString
        }
      ]
    }
  }
}

// HTTP-napló 3 napig. Az app konzolkimenete (az „[indulás]” sorok) a web.config szerint a LogFiles/stdout alá kerül.
resource webLogs 'Microsoft.Web/sites/config@2023-12-01' = {
  parent: web
  name: 'logs'
  properties: {
    httpLogs: {
      fileSystem: {
        enabled: true
        retentionInDays: 3
        retentionInMb: 100
      }
    }
  }
}

// ---------- Budget riasztás: 1 € / hó ----------

resource budget 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: '${namePrefix}-budget'
  properties: {
    category: 'Cost'
    amount: 1
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      actualAnyCost: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 1 // a budget 1%-a, vagyis már ~0,01 € tényleges költségnél szól
        thresholdType: 'Actual'
        contactEmails: [ budgetEmail ]
      }
      forecasted: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Forecasted'
        contactEmails: [ budgetEmail ]
      }
    }
  }
}

output webAppUrl string = 'https://${web.properties.defaultHostName}'
output googleRedirectUri string = 'https://${web.properties.defaultHostName}/signin-google'
output webAppName string = web.name
