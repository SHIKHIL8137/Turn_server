// Jenkins CI/CD pipeline for StrangerChatApp self-hosted coturn (Turn_server)
// Runs on the shared home-server agent ('kavlien-ci') from main only.
pipeline {
  agent { label 'kavlien-ci' }

  options {
    disableConcurrentBuilds()
    timeout(time: 15, unit: 'MINUTES')
    buildDiscarder(logRotator(numToKeepStr: '20'))
  }

  environment {
    COTURN_DIR = "${WORKSPACE}/infrastructure/coturn"
    STORAGE_DIR = "/srv/storage/coturn"
    DEPLOY_DIR = "/opt/strangerchat/infrastructure/coturn"
  }

  stages {
    stage('Checkout') {
      steps {
        checkout scm
        sh 'git --no-pager log -1 --format="%H %an %s"'
      }
    }

    stage('Unit & Config Validation Tests') {
      steps {
        sh '''
          node --version
          node --test tests/coturn-credentials.test.mjs
          sh tests/validate-config.test.sh
        '''
      }
    }

    stage('Deploy Coturn (main only)') {
      when {
        branch 'main'
        beforeAgent true
      }
      steps {
        sh '''
          set -eu
          if [ ! -f "${STORAGE_DIR}/.env" ] || [ ! -f "${STORAGE_DIR}/secrets/turn_static_auth_secret" ]; then
            echo "WARN: ${STORAGE_DIR}/.env or secrets/turn_static_auth_secret not provisioned yet. Skipping live deploy."
            exit 0
          fi

          mkdir -p "${DEPLOY_DIR}/secrets" "${DEPLOY_DIR}/certs"
          cp -a "${COTURN_DIR}/." "${DEPLOY_DIR}/"
          install -m 0600 "${STORAGE_DIR}/.env" "${DEPLOY_DIR}/.env"
          install -m 0600 "${STORAGE_DIR}/secrets/turn_static_auth_secret" "${DEPLOY_DIR}/secrets/turn_static_auth_secret"

          if [ -f "${STORAGE_DIR}/certs/fullchain.pem" ] && [ -f "${STORAGE_DIR}/certs/privkey.pem" ]; then
            install -m 0644 -o 65534 -g 65533 "${STORAGE_DIR}/certs/fullchain.pem" "${DEPLOY_DIR}/certs/fullchain.pem"
            install -m 0600 -o 65534 -g 65533 "${STORAGE_DIR}/certs/privkey.pem" "${DEPLOY_DIR}/certs/privkey.pem"
          fi

          cd "${DEPLOY_DIR}"
          ./scripts/validate-config.sh
          docker compose build --pull
          docker compose up -d --wait --wait-timeout 90
          docker compose ps
        '''
      }
    }
  }

  post {
    always {
      echo "build=${env.BUILD_NUMBER} commit=${env.GIT_COMMIT} result=${currentBuild.currentResult}"
    }
  }
}
