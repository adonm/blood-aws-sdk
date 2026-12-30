---
layout: home
title: AWS, native in Blood
titleTemplate: blood-aws
description: "An AWS SDK and a Lambda runtime for the Blood programming language: one client for each service, generated from AWS's Smithy models and provided as a layer, on top of the AWS Common Runtime, and the runtime with which a Blood program is an AWS Lambda function."
markdownStyles: false
---

<Landing>
<template #code>

<<< @/../examples/guide.blood#hero{blood}

</template>
<template #wiring>

<<< @/../examples/guide.blood#hero-wiring{blood}

</template>
<template #declarations>

<<< @/.vitepress/excerpts/declarations.blood

</template>
</Landing>
