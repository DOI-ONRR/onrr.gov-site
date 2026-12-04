<script setup>
import getPressReleasesByStatus from '@/graphql/queries/collections/press_releases/getPressReleasesByStatus.gql'
import getReporterLetters from '@/graphql/queries/collections/reporter_letters/getReporterLetters.gql'
import getAnnouncements from '@/graphql/queries/collections/announcements/getAnnouncements.gql'

const props = defineProps({
  block: { type: Object, required: true },
})

const { assetUrl, resolveImages } = useCmsContent()

const route = useRoute()
const collection = computed(() => props.block.collection)

const viewAllConfig = {
  reporter_letters: { label: 'View All Reporter Letters', url: '/references/reporter-letters' },
  press_releases: { label: 'View All Press Releases', url: '/about/public-affairs' },
}

const isFullPage = computed(() => {
  const config = viewAllConfig[collection.value]
  return config && route.path === config.url
})

const viewAll = computed(() => {
  if (isFullPage.value) return null
  return viewAllConfig[collection.value] || null
})

const { data: pressData } = collection.value === 'press_releases'
  ? await useAsyncQuery(getPressReleasesByStatus, { status: 'published' })
  : { data: ref(null) }

const { data: lettersData } = collection.value === 'reporter_letters'
  ? await useAsyncQuery(getReporterLetters)
  : { data: ref(null) }

const { data: announcementsData } = collection.value === 'announcements'
  ? await useAsyncQuery(getAnnouncements)
  : { data: ref(null) }

const items = computed(() => {
  let all = []
  if (collection.value === 'press_releases') {
    all = pressData.value?.press_releases ?? []
  } else if (collection.value === 'reporter_letters') {
    all = lettersData.value?.reporter_letters ?? []
  } else if (collection.value === 'announcements') {
    all = announcementsData.value?.announcements ?? []
  }
  // Inline list/card collections (press releases, reporter letters, announcements) aren't
  // paginated — honor the block's items_per_page as the cap, defaulting to 5.
  return all.slice(0, props.block.items_per_page || 5)
})
</script>

<template>
  <div v-if="block.header" v-html="sanitizeHtml(block.header)" class="margin-top-4"></div>
  <ContactHub v-if="collection === 'contact_topics'" />
  <!-- contacts scoped to a contact_topic → the per-topic directory; else legacy page-level -->
  <ContactDirectory
    v-else-if="collection === 'contacts' && block.contact_topic?.slug"
    :topic="block.contact_topic.slug"
    :items-per-page="block.items_per_page"
  />
  <Contacts v-else-if="collection === 'contacts'" :page="block.page" :items-per-page="block.items_per_page" />
  <IndexZones v-else-if="collection === 'index_zones'" :items-per-page="block.items_per_page" />
  <Ibmp v-else-if="collection === 'ibmp'" :items-per-page="block.items_per_page" />
  <IndianGasMajorPortion v-else-if="collection === 'indian_gas_major_portion'" :items-per-page="block.items_per_page" />
  <Nymex v-else-if="collection === 'NYMEX'" :items-per-page="block.items_per_page" />
  <PlantSpecificUcas v-else-if="collection === 'plant_specific_ucas'" :items-per-page="block.items_per_page" />
  <Rulemakings v-else-if="collection === 'rulemakings'" />
  <Handbooks v-else-if="collection === 'handbooks'" />
  <InterestOilAndGas v-else-if="collection === 'Interest_Oil_and_Gas'" />
  <InterestSolids v-else-if="collection === 'Interest_Solids'" />
  <ReporterLetters v-else-if="collection === 'reporter_letters' && isFullPage" :items-per-page="block.items_per_page" />
  <PressReleases v-else-if="collection === 'press_releases' && isFullPage" :status="block.item_status || 'published'" :items-per-page="block.items_per_page" :paginate="true" />
  <template v-else-if="isFullPage" />
  <template v-else-if="collection === 'announcements'">
    <div v-for="item in items" :key="item.id" class="usa-card margin-bottom-3">
      <div class="usa-card__container">
        <div class="usa-card__header">
          <h3 class="usa-card__heading">{{ item.title }}</h3>
        </div>
        <div v-if="item.content" class="usa-card__body" v-html="sanitizeHtml(resolveImages(item.content))" />
      </div>
    </div>
  </template>
  <template v-else>
    <ul class="usa-list usa-list--unstyled">
      <li v-for="item in items" :key="item.id" class="margin-bottom-1">
        <a
          v-if="item.file?.id"
          :href="assetUrl(item.file.id)"
          target="_blank"
          class="usa-link"
        >
          {{ item.title }}
        </a>
        <a
          v-else-if="item.link"
          :href="item.link"
          target="_blank"
          class="usa-link"
        >
          {{ item.title }}
        </a>
        <span v-else>{{ item.title }}</span>
      </li>
    </ul>
  </template>
  <div v-if="viewAll" class="display-flex flex-justify-center margin-top-2">
    <NuxtLink :to="viewAll.url" class="usa-button">
      {{ viewAll.label }}
    </NuxtLink>
  </div>
</template>
