Feature: Revenue dataset preview

  Scenario: Revenue renders a flat pivot (Revenue type by default) with currency values
    Given I navigate to the revenue dataset page
    Then the revenue pivot has row "Royalties"
    And the revenue pivot shows a currency value
    And the revenue pivot is a flat table

  Scenario: The revenue filters are Period, Year, Land type, Revenue type, Region and Commodity
    Given I navigate to the revenue dataset page
    Then the revenue filter "Period" is present
    And the revenue filter "From" is present
    And the revenue filter "Land type" is present
    And the revenue filter "Revenue type" is present
    And the revenue filter "State/Offshore Region" is present
    And the revenue filter "Commodity" is present

  Scenario: Breaking out by Commodity groups the flat table by commodity
    Given I navigate to the revenue dataset page
    When I set the revenue breakout to "Commodity"
    Then the revenue pivot has column header "Commodity"
    And the revenue pivot has row "Oil"
    And the revenue pivot has row "Not tied to a commodity"

  Scenario: Breaking out by County labels and orders rows by state then county
    Given I navigate to the revenue dataset page
    When I set the revenue breakout to "County"
    Then the revenue pivot has column header "County"
    And the first revenue pivot row is "Alabama, Baldwin County"

  Scenario: Sorting by the breakout column reorders the flat table alphabetically
    Given I navigate to the revenue dataset page
    Then the first revenue pivot row is "Royalties"
    When I sort the revenue table by "Revenue type"
    Then the first revenue pivot row is "Bonus"

  Scenario: Filter values are read from the URL query parameters
    Given I navigate to the revenue dataset page with query "?revenueTypes=Royalties"
    Then the revenue type filter shows "Royalties"

  Scenario: Changing a filter reflects into the URL query
    Given I navigate to the revenue dataset page
    When I set the revenue period to "Monthly"
    Then the page URL contains "period=monthly"

  Scenario: The Period selector offers Monthly, Calendar year and Fiscal year
    Given I navigate to the revenue dataset page
    Then the revenue period options are "Monthly", "Calendar year" and "Fiscal year"

  Scenario: Switching the Period to Monthly groups the table with month detail
    Given I navigate to the revenue dataset page
    Then the revenue pivot is a flat table
    When I set the revenue period to "Monthly"
    Then the revenue pivot has group band "Royalties"
    And the revenue pivot has column header "Month"

  Scenario: The chart is a multi-series currency chart (not small multiples)
    Given I navigate to the revenue dataset page
    Then the revenue chart title contains "fiscal year"
    And the revenue chart is not small multiples

  Scenario: A dataset with no scope or publication hides those section headers
    Given I navigate to the revenue dataset page
    Then the dataset section "Scope" is not rendered
    And the dataset section "Data publication" is not rendered
